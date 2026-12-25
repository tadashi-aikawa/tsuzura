import Foundation

/// フォルダ直下の名前と種類を、`getattrlistbulk` でまとめて読む。
/// 項目ごとにURLを作る `FileManager` の列挙では、件数の多いフォルダに時間がかかるときに使う。
enum BulkDirectoryListing {
    struct Entry {
        enum Kind { case file, folder, other }
        let name: String
        let kind: Kind
        /// パッケージかボリュームの可能性があるフォルダ。確定にはURLへの問い合わせが要る。
        let needsFolderCheck: Bool
    }

    private static let bufferSize = 64 * 1024
    // 返る値の並び。長さと返った属性の集合の後ろに、要求した属性がビットの順に続く。
    private static let nameOffset = 24, typeOffset = 32, finderInfoOffset = 36, flagsOffset = 68, mountOffset = 72

    /// 隠しファイルを除いて順に渡す。`body` が `false` を返すと止める。
    /// 読めないフォルダと、シンボリックリンクのフォルダでは何も渡さない。
    static func visit(_ folder: URL, _ body: (Entry) -> Bool) {
        let descriptor = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_OBJTYPE)
            | attrgroup_t(ATTR_CMN_FNDRINFO) | attrgroup_t(ATTR_CMN_FLAGS)
        attributes.dirattr = attrgroup_t(ATTR_DIR_MOUNTSTATUS)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 8)
        defer { buffer.deallocate() }
        while true {
            // 対応していない属性も0で埋めさせ、並びを固定する。
            let count = getattrlistbulk(descriptor, &attributes, buffer, bufferSize, UInt64(FSOPT_PACK_INVAL_ATTRS))
            guard count > 0 else { return }
            var item = UnsafeRawPointer(buffer)
            for _ in 0..<count {
                defer { item += Int(item.loadUnaligned(as: UInt32.self)) }
                let reference = item + nameOffset
                let name = (reference + Int(reference.loadUnaligned(as: Int32.self))).assumingMemoryBound(to: CChar.self)
                let flags = (item + flagsOffset).loadUnaligned(as: UInt32.self)
                guard name[0] != 0x2E, flags & UInt32(UF_HIDDEN) == 0 else { continue }
                let kind: Entry.Kind = switch (item + typeOffset).loadUnaligned(as: fsobj_type_t.self) {
                case VREG.rawValue: .file
                case VDIR.rawValue: .folder
                default: .other
                }
                let hasBundleBit = (item + finderInfoOffset + 8).load(as: UInt8.self) & 0x20 != 0
                let needsCheck = kind == .folder && (hasBundleBit || strchr(name, 0x2E) != nil
                    || (item + mountOffset).loadUnaligned(as: UInt32.self) != 0)
                guard body(Entry(name: String(cString: name), kind: kind, needsFolderCheck: needsCheck)) else { return }
            }
        }
    }
}
