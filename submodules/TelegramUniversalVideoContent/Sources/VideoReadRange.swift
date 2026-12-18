enum VideoReadRange {
    static func chunkLength(offset: Int64, end: Int64) -> Int? {
        guard offset >= 0, offset <= end else {
            return nil
        }
        return Int(min(256 * 1024, end - offset))
    }

    static func end(start: Int64, length: Int, all: Bool, size: Int64) -> Int64? {
        guard start >= 0, start <= size, all || length >= 0 else {
            return nil
        }
        return all ? size : start + min(size - start, Int64(length))
    }
}
