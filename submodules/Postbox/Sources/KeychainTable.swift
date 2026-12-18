import Foundation

final class KeychainTable: Table {
    static func tableSpec(_ id: Int32) -> ValueBoxTable {
        return ValueBoxTable(id: id, keyType: .binary, compactValuesOnCreation: false)
    }
    
    struct Protection {
        let cipher: SessionDataProtection
        let prefix: Data

        func context(_ key: ValueBoxKey) -> Data {
            return self.prefix + Data(bytes: key.memory, count: key.length)
        }
    }

    // The marker and all converted rows commit in one SQLite transaction. No keychain
    // IPC on reads/writes. A second process rechecks the marker under the writer lock.
    static func prepareProtection(valueBox: SqliteValueBox, account: String, protection: SessionDataProtection, readOnly: Bool) -> Bool {
        let table = self.tableSpec(1)
        let marker = ValueBoxKey("nanogram.protected-rows.v1")
        let rows = Protection(cipher: protection, prefix: Data("postbox.v1/\(account)/".utf8))
        let context = rows.context(marker)
        func authenticated() -> Bool? {
            guard let data = valueBox.get(table, key: marker)?.makeData() else {
                return nil
            }
            return (try? protection.open(data, context: context)) == Data([1])
        }
        if let valid = authenticated() {
            if valid {
                valueBox.sessionRows = rows
            }
            return valid
        }
        guard !readOnly, valueBox.tryBegin() else {
            return false
        }
        var updates: [(ValueBoxKey, Data)] = []
        do {
            if authenticated() == nil {
                valueBox.scan(table, values: { key, buffer in
                    updates.append((key, buffer.makeData()))
                    return true
                })
                let sealed = try updates.map { (key, data) in
                    (key, try protection.seal(data, context: rows.context(key)))
                }
                let receipt = try protection.seal(Data([1]), context: context)
                for (key, data) in sealed {
                    valueBox.set(table, key: key, value: MemoryBuffer(data: data))
                }
                valueBox.set(table, key: marker, value: MemoryBuffer(data: receipt))
            }
        } catch {
            valueBox.commit()
            return false
        }
        guard valueBox.tryCommit(), authenticated() == true else {
            return false
        }
        valueBox.sessionRows = rows
        return true
    }

    private var protection: Protection? {
        return (self.valueBox as? SqliteValueBox)?.sessionRows
    }

    private func key(_ string: String) -> ValueBoxKey {
        return ValueBoxKey(string)
    }
    
    func get(_ key: String) -> Data? {
        let row = self.key(key)
        guard let data = self.valueBox.get(self.table, key: row)?.makeData() else {
            return nil
        }
        guard let protection = self.protection else {
            return data
        }
        return try? protection.cipher.open(data, context: protection.context(row))
    }
    
    func set(_ key: String, value: Data) {
        let row = self.key(key)
        let data: Data
        if let protection = self.protection {
            guard let sealed = try? protection.cipher.seal(value, context: protection.context(row)) else {
                postboxLog("Failed to protect session row")
                return
            }
            data = sealed
        } else {
            data = value
        }
        self.valueBox.set(self.table, key: row, value: MemoryBuffer(data: data))
    }
    
    func remove(_ key: String) {
        self.valueBox.remove(self.table, key: self.key(key), secure: self.protection != nil)
    }
}
