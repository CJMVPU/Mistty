/// Interpret the same captured field table according to the selected Kitty
/// action. Validation here precedes base64 decoding and ownership transfer.
nonisolated extension KittyCommandReader {
    private subscript(_ key: Unicode.Scalar) -> UInt32 { field(UInt8(ascii: key)) ?? 0 }

    private func transmission() -> KittyTransmission? {
        var result = KittyTransmission()
        let format = self["f"]
        switch format {
        case 24: result.format = 0 // RGB
        case 100: result.format = 2 // PNG
        default:
            result.format = 1 // RGBA is the default, including f=0.
            result.format_unknown = format != 0 && format != 32
        }
        switch field(UInt8(ascii: "t")) {
        case nil, UInt32(UInt8(ascii: "d")): result.medium = 0 // direct
        case UInt32(UInt8(ascii: "f")): result.medium = 1 // file
        case UInt32(UInt8(ascii: "t")): result.medium = 2 // temporary file
        case UInt32(UInt8(ascii: "s")): result.medium = 3 // shared memory
        default: return nil
        }
        if let compression = field(UInt8(ascii: "o")) {
            guard compression == UInt8(ascii: "z") else { return nil }
            result.compression = 1
        }
        result.width = self["s"]
        result.height = self["v"]
        result.size = self["S"]
        result.offset = self["O"]
        result.image_id = self["i"]
        result.image_number = self["I"]
        result.placement_id = self["p"]
        result.more_chunks = result.medium == 0 && self["m"] != 0
        result.usage = self["N"]
        return result
    }

    private func display() -> KittyDisplay {
        .init(image_id: self["i"], image_number: self["I"], placement_id: self["p"], x: self["x"], y: self["y"],
              width: self["w"], height: self["h"], x_offset: self["X"], y_offset: self["Y"], columns: self["c"], rows: self["r"],
              cursor_movement: self["C"] == 1 ? 1 : 0, virtual_placement: self["U"] != 0,
              parent_id: self["P"], parent_placement_id: self["Q"], horizontal_offset: Int32(bitPattern: self["H"]),
              vertical_offset: Int32(bitPattern: self["V"]), z: Int32(bitPattern: self["z"]))
    }

    private func deletion() -> KittyDeleteRequest? {
        let value = field(UInt8(ascii: "d")) ?? UInt32(UInt8(ascii: "a"))
        guard let byte = UInt8(exactly: value) else { return nil }
        let kind = byte | 0x20
        switch kind {
        case UInt8(ascii: "a"), UInt8(ascii: "i"), UInt8(ascii: "n"), UInt8(ascii: "c"), UInt8(ascii: "f"),
             UInt8(ascii: "p"), UInt8(ascii: "q"), UInt8(ascii: "r"), UInt8(ascii: "x"), UInt8(ascii: "y"), UInt8(ascii: "z"):
            return .init(image_id: self["i"], image_number: self["I"], placement_id: self["p"], x: self["x"], y: self["y"],
                         frame: self["r"], z: Int32(bitPattern: self["z"]), kind: kind, delete_images: byte != kind)
        default: return nil
        }
    }

    func parameters(action: UInt8, into output: UnsafeMutablePointer<KittyParameters>) -> UInt8 {
        switch action {
        case UInt8(ascii: "t"), UInt8(ascii: "q"):
            guard let tx = transmission() else { return KittyResult.invalidFormat }
            output.pointee.transmission = tx
        case UInt8(ascii: "T"):
            guard let tx = transmission() else { return KittyResult.invalidFormat }
            output.pointee.transmit_display = .init(transmission: tx, display: display())
        case UInt8(ascii: "p"):
            output.pointee.display = display()
        case UInt8(ascii: "d"):
            guard let request = deletion() else { return KittyResult.invalidFormat }
            output.pointee.deletion = request
        case UInt8(ascii: "f"):
            guard let tx = transmission() else { return KittyResult.invalidFormat }
            output.pointee.frame = .init(transmission: tx, x: self["x"], y: self["y"], create_frame: self["c"], edit_frame: self["r"],
                                         gap_ms: Int32(bitPattern: self["z"]), composition_mode: self["X"] == 1 ? 1 : 0, background: self["Y"])
        case UInt8(ascii: "a"):
            let state = self["s"]
            output.pointee.control = .init(image_id: self["i"], image_number: self["I"], placement_id: self["p"],
                                           action: state <= 3 ? UInt8(state) : 0, frame: self["r"], gap_ms: Int32(bitPattern: self["z"]),
                                           current_frame: self["c"], loops: self["v"])
        case UInt8(ascii: "c"):
            output.pointee.composition = .init(image_id: self["i"], image_number: self["I"], placement_id: self["p"],
                                               dest_frame: self["c"], source_frame: self["r"], x: self["x"], y: self["y"],
                                               width: self["w"], height: self["h"], left_edge: self["X"], top_edge: self["Y"],
                                               composition_mode: self["C"] == 0 ? 0 : 1)
        default:
            return KittyResult.invalidFormat
        }
        return KittyResult.ok
    }
}
