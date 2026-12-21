package com.tw93.miaoyan.android

import com.tw93.miaoyan.android.data.RestorePolicy
import com.tw93.miaoyan.android.data.TrashItemPathPolicy
import com.tw93.miaoyan.android.data.TrashManifestCodec
import org.eclipse.jgit.api.Git
import org.junit.Assert.assertEquals
import org.junit.Assume.assumeNotNull
import org.junit.Test
import java.io.File
import java.nio.file.Files

class GitTrashInteropTest {
    @Test
    fun restoreSwiftTrash() {
        val path = System.getenv("MIAOYAN_INTEROP_ROOT")
        assumeNotNull(path)
        val root = File(requireNotNull(path))
        val copy = root.resolve("android")
        Git.cloneRepository().setURI(root.resolve("remote.git").toURI().toString()).setDirectory(copy).call().use { git ->
            val manifest = copy.resolve(".Trash/manifest.v1")
            val entry = TrashManifestCodec.decode(manifest.readText()).single()
            assertEquals("План 🐈.md", entry.originalRelativePath)
            assertEquals(".Trash/items/e672a101-7c86-4bb3-89d9-e8f0fe582a72/План 🐈.md", entry.trashRelativePath)
            assertEquals(entry.id, TrashItemPathPolicy.itemId(entry.trashRelativePath))
            val payload = copy.resolve(entry.trashRelativePath)
            assertEquals("跨平台\n", payload.readText())
            val destination = RestorePolicy.destinationRelativePath(entry.originalRelativePath, true)
            Files.move(payload.toPath(), copy.resolve(destination).toPath())
            manifest.writeText(TrashManifestCodec.encode(emptyList()))
            git.add().addFilepattern(".").call()
            git.commit().setAll(true).setMessage("Restore").setAuthor("Test", "test@localhost").call()
            git.push().call()
        }
    }
}
