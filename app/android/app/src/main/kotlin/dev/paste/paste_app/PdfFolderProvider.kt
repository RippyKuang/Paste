package dev.paste.paste_app

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.database.Cursor
import android.database.MatrixCursor
import android.os.CancellationSignal
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.provider.DocumentsContract.Root
import android.provider.DocumentsProvider
import java.io.File
import java.io.FileNotFoundException

/** Let system Files browse the requested PDF without copying it out of private storage. */
class PdfFolderProvider : DocumentsProvider() {
    private data class Selection(val file: File, val name: String)

    companion object {
        private const val FOLDER = "pdf"
        private const val PDF = "application/pdf"
        private val columns = arrayOf(
            Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE,
            Document.COLUMN_SIZE, Document.COLUMN_LAST_MODIFIED, Document.COLUMN_FLAGS,
        )

        // Only the explicitly revealed attachment is listed. Never resolve a
        // caller-supplied document ID as a filesystem path.
        @Volatile private var selection: Selection? = null

        fun show(activity: Activity, file: File, title: String): Boolean {
            if (!file.name.matches(Regex("[0-9a-f]{64}\\.pdf"))) return false
            val pdfRoot = File(activity.filesDir, "paste_vault/blobs/pdf").canonicalFile
            val attachment = File(pdfRoot, file.nameWithoutExtension)
            // Android can alias /data/user/0 to /data/data. Compare both
            // canonical paths while still rejecting links outside the vault.
            val resolved = file.canonicalFile
            // A locked legacy attachment can still be directly under pdfRoot.
            if (resolved.name != file.name || !resolved.isFile ||
                (resolved.parentFile != attachment && resolved.parentFile != pdfRoot)
            ) return false
            val name = title.trim().replace('/', '_').replace('\\', '_').ifEmpty { file.name }
            selection = Selection(resolved, if (name.endsWith(".pdf", true)) name else "$name.pdf")
            val authority = "${activity.packageName}.pdfs"
            val children = DocumentsContract.buildChildDocumentsUri(authority, FOLDER)
            activity.contentResolver.notifyChange(children, null)
            val root = DocumentsContract.buildRootUri(authority, FOLDER)
            val directory = DocumentsContract.buildDocumentUri(authority, FOLDER)
            for (intent in listOf(
                Intent(Intent.ACTION_VIEW).setDataAndType(root, Root.MIME_TYPE_ITEM),
                Intent(Intent.ACTION_VIEW).setDataAndType(directory, Document.MIME_TYPE_DIR),
            )) {
                try {
                    activity.startActivity(intent)
                    return true
                } catch (_: ActivityNotFoundException) {
                    // Some file managers handle only document directories.
                }
            }
            return false
        }
    }

    override fun onCreate() = true

    override fun queryRoots(projection: Array<String>?): Cursor {
        val roots = MatrixCursor(projection ?: arrayOf(
            Root.COLUMN_ROOT_ID, Root.COLUMN_DOCUMENT_ID, Root.COLUMN_TITLE,
            Root.COLUMN_FLAGS, Root.COLUMN_MIME_TYPES, Root.COLUMN_ICON,
        ))
        roots.newRow().add(Root.COLUMN_ROOT_ID, FOLDER).add(Root.COLUMN_DOCUMENT_ID, FOLDER)
            .add(Root.COLUMN_TITLE, "Paste").add(Root.COLUMN_MIME_TYPES, PDF)
            .add(Root.COLUMN_ICON, R.mipmap.ic_launcher)
            .add(Root.COLUMN_FLAGS, Root.FLAG_LOCAL_ONLY or Root.FLAG_SUPPORTS_IS_CHILD)
        return roots
    }

    private fun MatrixCursor.addPdf(pdf: Selection) {
        newRow().add(Document.COLUMN_DOCUMENT_ID, pdf.file.name)
            .add(Document.COLUMN_DISPLAY_NAME, pdf.name).add(Document.COLUMN_MIME_TYPE, PDF)
            .add(Document.COLUMN_SIZE, pdf.file.length())
            .add(Document.COLUMN_LAST_MODIFIED, pdf.file.lastModified()).add(Document.COLUMN_FLAGS, 0)
    }

    private fun selected(id: String) = selection?.takeIf { it.file.name == id && it.file.isFile }
        ?: throw FileNotFoundException()

    override fun queryDocument(documentId: String, projection: Array<String>?): Cursor {
        val cursor = MatrixCursor(projection ?: columns)
        if (documentId == FOLDER) {
            cursor.newRow().add(Document.COLUMN_DOCUMENT_ID, FOLDER)
                .add(Document.COLUMN_DISPLAY_NAME, "Paste")
                .add(Document.COLUMN_MIME_TYPE, Document.MIME_TYPE_DIR).add(Document.COLUMN_FLAGS, 0)
        } else {
            cursor.addPdf(selected(documentId))
        }
        return cursor
    }

    override fun queryChildDocuments(parentDocumentId: String, projection: Array<String>?, sortOrder: String?): Cursor {
        if (parentDocumentId != FOLDER) throw FileNotFoundException()
        val cursor = MatrixCursor(projection ?: columns)
        val app = requireNotNull(context)
        cursor.setNotificationUri(app.contentResolver,
            DocumentsContract.buildChildDocumentsUri("${app.packageName}.pdfs", FOLDER))
        selection?.takeIf { it.file.isFile }?.let { cursor.addPdf(it) }
        return cursor
    }

    override fun isChildDocument(parentDocumentId: String, documentId: String) =
        parentDocumentId == FOLDER && documentId == selection?.file?.name

    override fun openDocument(documentId: String, mode: String, signal: CancellationSignal?): ParcelFileDescriptor {
        if (mode != "r") throw FileNotFoundException()
        return ParcelFileDescriptor.open(selected(documentId).file, ParcelFileDescriptor.MODE_READ_ONLY)
    }
}
