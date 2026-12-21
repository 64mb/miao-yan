package com.tw93.miaoyan.android.data

import java.io.File
import java.util.Base64
import java.util.UUID
import com.tw93.miaoyan.android.model.LibraryItemKind

data class TrashManifestEntry(
    val id: String,
    val originalRelativePath: String,
    val trashRelativePath: String,
    val deletedAtMillis: Long,
)

object TrashManifestCodec {
    private const val Header = "MiaoYanTrashManifest\t1"

    fun encode(entries: List<TrashManifestEntry>): String = buildString {
        appendLine(Header)
        entries.sortedBy { it.id }.forEach { entry ->
            appendLine(
                listOf(
                    entry.id,
                    entry.originalRelativePath,
                    entry.trashRelativePath,
                    entry.deletedAtMillis.toString(),
                ).joinToString("\t", transform = ::encodeField),
            )
        }
    }

    fun decode(content: String): List<TrashManifestEntry> = decodeLines(content.lineSequence())

    internal fun decodeLines(lines: Sequence<String>): List<TrashManifestEntry> {
        val iterator = lines.iterator()
        if (!iterator.hasNext() || iterator.next() != Header) return emptyList()
        return iterator.asSequence().mapNotNull { line ->
            if (line.isBlank()) return@mapNotNull null
            val encodedFields = line.split('\t')
            if (encodedFields.size != FieldCount) return@mapNotNull null
            val fields = encodedFields.map { decodeField(it) ?: return@mapNotNull null }
            TrashManifestEntry(
                id = fields[0],
                originalRelativePath = fields[1],
                trashRelativePath = fields[2],
                deletedAtMillis = fields[3].toLongOrNull() ?: return@mapNotNull null,
            )
        }.toList()
    }

    private fun encodeField(value: String): String =
        Base64.getUrlEncoder().withoutPadding().encodeToString(value.toByteArray(Charsets.UTF_8))

    private fun decodeField(value: String): String? = runCatching {
        Base64.getUrlDecoder().decode(value).toString(Charsets.UTF_8)
    }.getOrNull()

    private const val FieldCount = 4
}

class TrashManifestStore(
    private val file: File,
    private val atomicWriter: (File, ByteArray) -> Unit,
) {
    fun load(): List<TrashManifestEntry> = runCatching {
        if (file.isFile) file.useLines(Charsets.UTF_8, TrashManifestCodec::decodeLines) else emptyList()
    }.getOrDefault(emptyList())

    fun upsert(entry: TrashManifestEntry) {
        write(load().filterNot { it.id == entry.id } + entry)
    }

    fun remove(id: String) {
        write(load().filterNot { it.id == id })
    }

    private fun write(entries: List<TrashManifestEntry>) {
        atomicWriter(file, TrashManifestCodec.encode(entries).toByteArray(Charsets.UTF_8))
    }
}

object TrashItemPathPolicy {
    fun itemId(itemRelativePath: String, kind: LibraryItemKind = LibraryItemKind.NOTE): String? {
        val segments = itemRelativePath.split('/')
        if (segments.size != 4 || segments[0] != ".Trash" || segments[1] != "items") return null
        val validPayload = when (kind) {
            LibraryItemKind.NOTE -> NotePathPolicy.isNote(segments[3])
            LibraryItemKind.FOLDER -> NotePathPolicy.validateFolderName(segments[3]) is NameResult.Valid
        }
        if (!validPayload) return null
        return runCatching { UUID.fromString(segments[2]).toString() }
            .getOrNull()
            ?.takeIf { it == segments[2].lowercase() }
    }
}

object RestorePolicy {
    fun destinationRelativePath(originalRelativePath: String?, originalParentExists: Boolean): String {
        val name = originalRelativePath?.substringAfterLast('/') ?: return ""
        return if (originalParentExists) originalRelativePath else name
    }
}
