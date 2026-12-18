package dev.paste.paste_app

import android.content.Context
import android.graphics.Color
import android.graphics.Path
import android.graphics.Rect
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

/**
 * Hardware front-buffered low-latency wet-ink overlay powered by Android Jetpack Ink
 * (`InProgressStrokesView` + `MotionEventPredictor` + unbuffered stylus dispatch).
 *
 * Layered directly above `FlutterView`:
 * - Intercepts fixed-width strokes only when the viewport is entirely on paper.
 * - Flutter draws pressure ink and any strokes near exposed paper edges with
 *   the same pressure curve and clipping as the committed strokes.
 * - Passes finger touches,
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
    private var itemId: String? = null
    private var activeTool: String = "pen"
    private var colorArgb: Int = 0xFF1D4ED8.toInt()
    private var strokeWidthPx: Float = 4.0f
    private var widthPt: Double = 2.0
    private var opacity: Float = 1.0f
    private var canvasBoundsPx: RectF? = null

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
        val itemId: String,
        val widthPt: Double,
        val tool: String,
        val colorArgb: Long,
        val opacity: Double,
        val samples: List<CapturedSample>,
    )

    private val currentSamples = ArrayList<CapturedSample>(128)
    private val pendingCaptures = HashMap<InProgressStrokeId, PendingStrokeCapture>()

    init {
        setWillNotDraw(true)
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        isClickable = false
        isFocusable = false
        addView(inProgressStrokesView)
        inProgressStrokesView.addFinishedStrokesListener(this)
    }

    fun configure(
        enabled: Boolean,
        itemId: String?,
        tool: String,
        colorArgb: Int,
        strokeWidthPx: Float,
        widthPt: Double,
        opacity: Float,
        canvasBoundsPx: RectF?,
    ) {
        val useOverlay = enabled && itemId != null && (tool == "marker" || tool == "highlighter")
        if (!useOverlay || this.itemId != itemId) cancelActiveStrokeIfAny(null)
        this.overlayEnabled = useOverlay
        this.itemId = itemId
        this.widthPt = widthPt
        this.activeTool = tool
        this.colorArgb = colorArgb
        this.strokeWidthPx = strokeWidthPx.coerceAtLeast(0.01f)
        this.opacity = opacity.coerceIn(0.05f, 1.0f)
        this.canvasBoundsPx = canvasBoundsPx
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

        // Flutter owns finger navigation/erasing, mouse input, and eraser tails.
        if (toolType != MotionEvent.TOOL_TYPE_STYLUS) {
            return false
        }

        // Stylus side/barrel button passes straight to Flutter (instant erase/lasso shortcut)
        val barrelButtons =
            MotionEvent.BUTTON_STYLUS_PRIMARY or MotionEvent.BUTTON_STYLUS_SECONDARY
        if ((event.buttonState and barrelButtons) != 0) {
            return false
        }

        val xPx = event.getX(actionIndex)
        val yPx = event.getY(actionIndex)
        val viewport = canvasBoundsPx ?: return false
        if (!viewport.contains(xPx, yPx)) return false

        // The pointer can move beyond the viewport after DOWN. Mask the
        // front buffer and clip the finished-stroke view during handoff.
        inProgressStrokesView.maskPath = Path().apply {
            fillType = Path.FillType.EVEN_ODD
            addRect(0f, 0f, width.toFloat(), height.toFloat(), Path.Direction.CW)
            addRect(viewport, Path.Direction.CW)
        }
        inProgressStrokesView.clipBounds = Rect().also { viewport.round(it) }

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
                // The pen owns this stream until it lifts, including incidental palm contacts.
                return true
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
                    itemId = checkNotNull(itemId),
                    widthPt = widthPt,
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
                "itemId" to cap.itemId,
                "widthPt" to cap.widthPt,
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
        val family = if (isHighlighter) StockBrushes.highlighter() else StockBrushes.marker()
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
        val epsilon = (strokeWidthPx * 0.08f).coerceAtMost(2.0f)
        return Brush.createWithColorIntArgb(
            family = family,
            colorIntArgb = argb,
            size = strokeWidthPx,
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
