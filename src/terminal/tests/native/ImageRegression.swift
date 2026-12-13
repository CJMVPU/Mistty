import Foundation

enum ImageRegression {
    private static func apc(_ body: String) -> String { "\u{1b}_G" + body + "\u{1b}\\" }

    static func run() throws {
        let upload = apc("a=t,f=32,s=2,v=1,i=73,m=1;/wAA/w==") + apc("m=0;AP8A/w==")
        let place = apc("a=p,i=73,p=4")
        let request = Data((upload + place + apc("a=p,i=74,p=5")).utf8)
        let expected = Data((apc("i=73;OK") + apc("i=73,p=4;OK") + apc("i=74,p=5;ENOENT: image not found")).utf8)
        for split in 0...request.count {
            let replay = try ReplayGrid(columns: 16, rows: 4, images: true)
            replay.feed(request.prefix(split))
            replay.feed(Data(request.dropFirst(split)))
            let storage = replay.grid.activeStorage.imageStore
            let actual = replay.capture.replies.reduce(into: Data()) { $0.append($1) }
            try check(actual == expected, "APC split \(split) replies \(actual as NSData)")
            try check(storage.placements.table.pointee.count == 1, "APC placement count")
            guard let image = storage.resolve(73, number: 0)?.pointee, let pixels = image.data.pixels else {
                throw ReplayError("APC split \(split) lost image")
            }
            try check(image.width == 2 && image.height == 1 && image.data.byte_count == 8, "RGBA dimensions")
            try check(UnsafeBufferPointer(start: pixels, count: 8).elementsEqual([255, 0, 0, 255, 0, 255, 0, 255]), "RGBA payload")
            try verify(storage, count: 1, bytes: 8)
        }
        for chunk in [1, 5, 4096] {
            try animation(chunk)
            try eviction(chunk)
            try mutation(chunk)
        }
        print("Checked \(request.count + 1) APC splits, frame storage, eviction, reset and image indexes")
    }

    private static func verify(_ store: KittyImageStore, count: Int, bytes: UInt64) throws {
        let view = store.view
        try check(view.count == count && store.budget.pointee.reserved == bytes, "Image budget \(view.count)/\(store.budget.pointee.reserved), expected \(count)/\(bytes)")
        var total: UInt64 = 0
        var ids = Set<UInt32>()
        for index in 0..<view.count {
            let image = view.records[index]
            try check(ids.insert(image.id).inserted && store.table.pointee.index(of: image.id) == index, "Image index mismatch")
            total += image.reservedBytes
        }
        try check(total == bytes && view.usage.pixels + view.usage.pending == total, "Image ownership accounting")
    }

    private static func animation(_ chunk: Int) throws {
        let replay = try ReplayGrid(columns: 8, rows: 3, images: true)
        let store = replay.grid.activeStorage.imageStore
        func send(_ value: String) { replay.feed(Data(apc(value).utf8), chunk: chunk) }
        send("a=t,f=24,s=2,v=1,i=91;////////")
        try verify(store, count: 1, bytes: 6)
        for index in 1...24 {
            send("a=f,i=91,f=24,s=2,v=1,m=1;/wAA")
            try check(store.loading.pointee != nil, "Frame chunk was not retained")
            send("m=0;AAD/")
            try check(store.loading.pointee == nil, "Frame chunk did not complete")
            try check(store.resolve(91, number: 0)?.pointee.animation?.pointee.frames.count == index, "Frame count \(index)")
            try verify(store, count: 1, bytes: UInt64(index + 1) * 8)
        }
        send("a=t,f=24,s=2,v=1,i=92,m=1;/wAA")
        replay.feed(Data("\u{1b}c".utf8), chunk: chunk)
        let reset = replay.grid.activeStorage.imageStore
        try check(reset.loading.pointee == nil, "RIS retained an incomplete upload")
        try verify(reset, count: 0, bytes: 0)
        send("a=t,f=32,s=1,v=1,i=93;/wAA/w==")
        try verify(reset, count: 1, bytes: 4)
    }

    private static func eviction(_ chunk: Int) throws {
        let replay = try ReplayGrid(columns: 20, rows: 8, images: true)
        let store = replay.grid.activeStorage.imageStore
        store.setLimit(280)
        func send(_ value: String) { replay.feed(Data(apc(value).utf8), chunk: chunk) }
        for id in 1...70 { send("a=t,f=32,s=1,v=1,i=\(id),q=2;/wAA/w==") }
        try verify(store, count: 70, bytes: 280)
        for id in [2, 11] { send("a=p,i=\(id),p=1,q=2") }
        let payload = Data(repeating: 255, count: 65 * 4).base64EncodedString()
        send("a=t,f=32,s=65,v=1,i=69,q=2;\(payload)")
        try verify(store, count: 6, bytes: 280)
        for id in UInt32(1)...70 {
            let present = store.resolve(id, number: 0) != nil
            try check(present == [2, 11, 67, 68, 69, 70].contains(id), "Eviction order \(id)")
        }
        store.setLimit(0)
        try verify(store, count: 0, bytes: 0)
        try check(store.placements.table.pointee.count == 0, "Placements outlived the last image")
    }

    private static func mutation(_ chunk: Int) throws {
        let replay = try ReplayGrid(columns: 12, rows: 6, images: true)
        let store = replay.grid.activeStorage.imageStore
        var live = Set<UInt32>()
        for pass in 0..<5 {
            for index in 0..<131 {
                let id = UInt32((index * 73 + pass * 31) % 131 + 1)
                let operation: String
                if (index + pass) % 3 == 1 {
                    live.remove(id)
                    operation = "a=d,d=I,i=\(id),q=2"
                } else {
                    live.insert(id)
                    operation = "a=t,f=32,s=1,v=1,i=\(id),q=2;AQIDBA=="
                }
                replay.feed(Data(apc(operation).utf8), chunk: chunk)
                try verify(store, count: live.count, bytes: UInt64(live.count * 4))
            }
            for id in UInt32(1)...131 {
                try check((store.resolve(id, number: 0) != nil) == live.contains(id), "Image map pass \(pass) id \(id)")
            }
        }
    }
}
