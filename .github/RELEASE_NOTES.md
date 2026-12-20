# V4.2.19 Nargacuga 🐾

1. macOS 编辑器不再用已移除笔记的旧内容覆盖同一路径下的新文件
2. Android 拒绝有损的 UTF-8 转换，避免保存时损坏笔记
3. 命令行工具在查找和搜索笔记时排除 Git 同步废纸篓

---

1. Prevented a stale macOS editor buffer from overwriting a replacement note at the same path
2. Android now rejects lossy UTF-8 conversions to protect note contents
3. The CLI now excludes Git Trash from note lookup and search
