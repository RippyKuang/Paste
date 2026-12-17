package dev.paste.paste_app

import android.content.Context
import android.graphics.Color
import android.graphics.RectF
import android.os.Build
import android.view.MotionEvent
import android.widget.FrameLayout
import androidx.ink.authoring.InProgressStrokeId
import androidx.ink.authoring.InProgressStrokesFinishedListener
import androidx.ink.authoring.InProgressStrokesView
import androidx.ink.brush.Brush
import androidx.ink.brush.StockBrushes
import androidx.ink.strokes.Stroke
import androidx.input.motionprediction.MotionEventPredictor
import kotlin.math.max

/**
 * Hardware front-buffered low-latency wet-ink overlay powered by Android Jetpack Ink
 * (`InProgressStrokesView` + `MotionEventPredictor` + unbuffered stylus dispatch).
 *
 * Layered directly above `FlutterView`:
 * - Intercepts active stylus (or finger when `stylusOnly == false`) inking strokes
 *   outside UI exclusion rectangles, rendering directly to the front buffer (<1 frame lag).
 * - Passes all finger touches (`TOOL_TYPE_FINGER` when `stylusOnly == true`),
 *   eraser-tail events (`TOOL_TYPE_ERASER`), stylus barrel-button events, and UI clicks
 *   directly through to Flutter without latency or texture copies.
 * - On `ACTION_UP`, hands the full 120-240Hz historical sample stream to Flutter and clears
 *   the front buffer only after Flutter confirms the dry stroke is painted (zero flicker).
 */
class PasteStylusOverlayView(
    context: Context,
    private val onStrokeCompleted: (payload: Map<String, Any>, onCommitted: () -> Unit) -> Unit,
) : FrameLayout(context), InProgressStrokesFinishedListener {

    private val inProgressStrokesView = InProgressStrokesView(context).apply {
        layoutParams = LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT)
    }

    private val predictor: MotionEventPredictor = MotionEventPredictor.newInstance(this)

    private var overlayEnabled: Boolean = false
    private var stylusOnly: Boolean = true
    private var activeTool: String = "pen"
    private var colorArgb: Int = 0xFF1D4ED8.toInt()
    private var strokeWidthPx: Float = 4.0f
    private var opacity: Float = 1.0f
    private var exclusionRectsPx: List<RectF> = emptyList()

    private var activePointerId: Int = MotionEvent.INVALID_POINTER_ID
    private var activeStrokeId: InProgressStrokeId? = null
    private var lastSampleTimeMs: Long = 0L

    private data class CapturedSample(
        val xLogical: Double,
        val yLogical: Double,
        val pressure: Double,
        val tilt: Double,
        val dtMs: Int,
    )

    private data class PendingStrokeCapture(
        val tool: String,
        val colorArgb: Long,
        val opacity: Double,
        val samples: List<CapturedSample>,
    )

    private val currentSamples = ArrayList<CapturedSample>(128)
    private val pendingCaptures = HashMap<InProgressStrokeId, PendingStrokeCapture>()

    init {
        setWillNotDraw(true)
        isClickable = false
        isFocusable = false
        addView(inProgressStrokesView)
        inProgressStrokesView.addFinishedStrokesListener(this)
    }

    fun configure(
        enabled: Boolean,
        stylusOnly: Boolean,
        tool: String,
        colorArgb: Int,
        strokeWidthPx: Float,
        opacity: Float,
        exclusionRectsPx: List<RectF>,
    ) {
        this.overlayEnabled = enabled
        this.stylusOnly = stylusOnly
        this.activeTool = tool
        this.colorArgb = colorArgb
        this.strokeWidthPx = strokeWidthPx.coerceIn(1.5f, 160f)
        this.opacity = opacity.coerceIn(0.05f, 1.0f)
        this.exclusionRectsPx = exclusionRectsPx
        if (!enabled) {
            cancelActiveStrokeIfAny(null)
        }
    }

    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        if (!overlayEnabled) return false

        val action = event.actionMasked
        val actionIndex = event.actionIndex
        val pointerId = event.getPointerId(actionIndex)

        // If a stroke is already being drawn by `activePointerId`, manage it exclusively
        if (activePointerId != MotionEvent.INVALID_POINTER_ID) {
            return handleOngoingStroke(event, action, actionIndex, pointerId)
        }

        // Only initiate new strokes on ACTION_DOWN
        if (action != MotionEvent.ACTION_DOWN) {
            return false
        }

        val toolType = event.getToolType(actionIndex)

        // Stylus tail eraser passes straight to Flutter's dual-mode vector eraser
        if (toolType == MotionEvent.TOOL_TYPE_ERASER) {
            return false
        }

        // Stylus side/barrel button passes straight to Flutter (instant erase/lasso shortcut)
        val barrelButtons =
            MotionEvent.BUTTON_STYLUS_PRIMARY or MotionEvent.BUTTON_STYLUS_SECONDARY
        if (toolType == MotionEvent.TOOL_TYPE_STYLUS && (event.buttonState and barrelButtons) != 0) {
            return false
        }

        // Palm rejection: when stylusOnly is active, fingers pass straight to Flutter for pan/pinch
        if (stylusOnly && toolType != MotionEvent.TOOL_TYPE_STYLUS) {
            return false
        }

        // Ignore huge palm contact patches even when finger drawing is allowed
        if (toolType == MotionEvent.TOOL_TYPE_FINGER && event.getSize(actionIndex) > 0.16f) {
            return false
        }

        // Never intercept touches inside Flutter's floating dock, pills, or top chrome
        val xPx = event.getX(actionIndex)
        val yPx = event.getY(actionIndex)
        for (rect in exclusionRectsPx) {
            if (rect.contains(xPx, yPx)) {
                return false
            }
        }

        // Begin ultra-low-latency unbuffered wet stroke!
        requestUnbufferedDispatch(event)
        predictor.record(event)

        val brush = buildBrush()
        val strokeId = inProgressStrokesView.startStroke(
            event = event,
            pointerId = pointerId,
            brush = brush,
        )

        activePointerId = pointerId
        activeStrokeId = strokeId
        lastSampleTimeMs = event.eventTime
        currentSamples.clear()
        appendSample(
            xPx = xPx,
            yPx = yPx,
            pressure = normalizePressure(event.getPressure(actionIndex), toolType),
            tilt = event.getAxisValue(MotionEvent.AXIS_TILT, actionIndex),
            timeMs = event.eventTime,
        )
        return true
    }

    private fun handleOngoingStroke(
        event: MotionEvent,
        action: Int,
        actionIndex: Int,
        eventPointerId: Int,
    ): Boolean {
        val strokeId = activeStrokeId ?: run {
            activePointerId = MotionEvent.INVALID_POINTER_ID
            return false
        }

        when (action) {
            MotionEvent.ACTION_POINTER_DOWN -> {
                val otherTool = event.getToolType(actionIndex)
                // If stylus is drawing and a palm/finger rests on screen, silently absorb the palm
                if (stylusOnly && otherTool != MotionEvent.TOOL_TYPE_STYLUS) {
                    return true
                }
                // Second finger down while finger-drawing -> cancel accidental stroke so pinch works
                cancelActiveStrokeIfAny(event)
                return false
            }

            MotionEvent.ACTION_MOVE -> {
                val activeIdx = event.findPointerIndex(activePointerId)
                if (activeIdx < 0) return true

                predictor.record(event)
                val toolType = event.getToolType(activeIdx)

                // Harvest ALL 120Hz–240Hz batched historical samples for razor-sharp curves
                val histCount = event.historySize
                for (h in 0 until histCount) {
                    appendSample(
                        xPx = event.getHistoricalX(activeIdx, h),
                        yPx = event.getHistoricalY(activeIdx, h),
                        pressure = normalizePressure(
                            event.getHistoricalPressure(activeIdx, h),
                            toolType,
                        ),
                        tilt = event.getHistoricalAxisValue(MotionEvent.AXIS_TILT, activeIdx, h),
                        timeMs = event.getHistoricalEventTime(h),
                    )
                }
                appendSample(
                    xPx = event.getX(activeIdx),
                    yPx = event.getY(activeIdx),
                    pressure = normalizePressure(event.getPressure(activeIdx), toolType),
                    tilt = event.getAxisValue(MotionEvent.AXIS_TILT, activeIdx),
                    timeMs = event.eventTime,
                )

                val predicted = predictor.predict()
                try {
                    inProgressStrokesView.addToStroke(
                        event = event,
                        pointerId = activePointerId,
                        strokeId = strokeId,
                        prediction = predicted,
                    )
                } finally {
                    predicted?.recycle()
                }
                return true
            }

            MotionEvent.ACTION_UP, MotionEvent.ACTION_POINTER_UP -> {
                if (eventPointerId != activePointerId) {
                    // Ignored palm lifted while stylus continues drawing
                    return true
                }
                val isSystemCanceled =
                    Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                        (event.flags and MotionEvent.FLAG_CANCELED) != 0
                if (isSystemCanceled) {
                    cancelActiveStrokeIfAny(event)
                    return true
                }

                val toolType = event.getToolType(actionIndex)
                appendSample(
                    xPx = event.getX(actionIndex),
                    yPx = event.getY(actionIndex),
                    pressure = normalizePressure(event.getPressure(actionIndex), toolType),
                    tilt = event.getAxisValue(MotionEvent.AXIS_TILT, actionIndex),
                    timeMs = event.eventTime,
                )

                pendingCaptures[strokeId] = PendingStrokeCapture(
                    tool = activeTool,
                    colorArgb = colorArgb.toLong() and 0xFFFFFFFFL,
                    opacity = opacity.toDouble(),
                    samples = ArrayList(currentSamples),
                )
                currentSamples.clear()
                activePointerId = MotionEvent.INVALID_POINTER_ID
                activeStrokeId = null

                inProgressStrokesView.finishStroke(event, eventPointerId, strokeId)
                return true
            }

            MotionEvent.ACTION_CANCEL -> {
                cancelActiveStrokeIfAny(event)
                return true
            }

            else -> return true
        }
    }

    private fun cancelActiveStrokeIfAny(event: MotionEvent?) {
        val sid = activeStrokeId
        if (sid != null) {
            try {
                inProgressStrokesView.cancelStroke(sid, event)
            } catch (_: Throwable) {
                // Ignore if already finalized
            }
            pendingCaptures.remove(sid)
        }
        activeStrokeId = null
        activePointerId = MotionEvent.INVALID_POINTER_ID
        currentSamples.clear()
    }

    override fun onStrokesFinished(strokes: Map<InProgressStrokeId, Stroke>) {
        if (strokes.isEmpty()) return
        val idsToClear = strokes.keys.toSet()

        val captures = strokes.keys.mapNotNull { id -> pendingCaptures.remove(id) }
        if (captures.isEmpty()) {
            inProgressStrokesView.removeFinishedStrokes(idsToClear)
            return
        }

        // Typically 1 stroke per lift; forward each and clear wet buffer once Flutter confirms paint
        var remaining = captures.size
        val markOneDone = {
            remaining -= 1
            if (remaining <= 0) {
                post {
                    inProgressStrokesView.removeFinishedStrokes(idsToClear)
                }
            }
        }

        for (cap in captures) {
            val pts = cap.samples.map { s ->
                mapOf(
                    "x" to s.xLogical,
                    "y" to s.yLogical,
                    "p" to s.pressure,
                    "t" to s.tilt,
                    "dt" to s.dtMs,
                )
            }
            val payload = mapOf<String, Any>(
                "tool" to cap.tool,
                "colorArgb" to cap.colorArgb,
                "opacity" to cap.opacity,
                "points" to pts,
            )
            onStrokeCompleted(payload, markOneDone)
        }
    }

    private fun buildBrush(): Brush {
        val isHighlighter = activeTool == "highlighter"
        val family = if (isHighlighter) {
            StockBrushes.highlighter()
        } else {
            StockBrushes.pressurePen()
        }
        val effectiveAlpha = if (isHighlighter) {
            (opacity.coerceIn(0.15f, 0.5f) * 255f).toInt().coerceIn(24, 140)
        } else {
            (opacity * 255f).toInt().coerceIn(1, 255)
        }
        val argb = Color.argb(
            effectiveAlpha,
            Color.red(colorArgb),
            Color.green(colorArgb),
            Color.blue(colorArgb),
        )
        val effectiveSize = if (isHighlighter) max(strokeWidthPx, 10f) else max(strokeWidthPx, 2f)
        val epsilon = (effectiveSize * 0.08f).coerceIn(0.25f, 2.0f)
        return Brush.createWithColorIntArgb(
            family = family,
            colorIntArgb = argb,
            size = effectiveSize,
            epsilon = epsilon,
        )
    }

    private fun appendSample(
        xPx: Float,
        yPx: Float,
        pressure: Float,
        tilt: Float,
        timeMs: Long,
    ) {
        val dpr = resources.displayMetrics.density.coerceAtLeast(1f)
        val lx = (xPx / dpr).toDouble()
        val ly = (yPx / dpr).toDouble()
        val dt = (timeMs - lastSampleTimeMs).coerceIn(0L, 5000L).toInt()
        lastSampleTimeMs = timeMs
        currentSamples.add(
            CapturedSample(
                xLogical = lx,
                yLogical = ly,
                pressure = pressure.toDouble(),
                tilt = tilt.toDouble(),
                dtMs = dt,
            ),
        )
    }

    private fun normalizePressure(raw: Float, toolType: Int): Float {
        if (toolType != MotionEvent.TOOL_TYPE_STYLUS) return 0.55f
        if (raw.isNaN() || raw <= 0f) return 0.45f
        return raw.coerceIn(0.05f, 1.0f)
    }
}
