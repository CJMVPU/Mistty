// Frame 1 uses the root image's gap. Subsequent gaps live with their pixels.
nonisolated struct KittyFrameGaps {
    let extra: KittyExtraFrames
    var count: UInt32 { extra.count + 1 }

    func get(_ index: UInt32, root: UInt32) -> UInt32 {
        index == 0 ? root : extra.first[Int(index - 1)].gap_ms
    }

    func set(_ index: UInt32, to value: UInt32, root: inout UInt32) {
        if index == 0 { root = value } else { extra.first[Int(index - 1)].gap_ms = value }
    }

    func hasDisplayableFrame(root: UInt32) -> Bool {
        if root != 0 { return true }
        return UnsafeBufferPointer(start: extra.first, count: Int(extra.count)).contains { $0.gap_ms != 0 }
    }
}

nonisolated extension KittyPlayback {
    fileprivate enum Mode: UInt8 { case stopped, loading, running }

    mutating func control(_ gaps: KittyFrameGaps, _ command: KittyFrameControl, notify: (Bool) -> Void) {
        if command.frame != 0 && command.frame <= gaps.count && command.gap_ms != 0 {
            gaps.set(command.frame - 1, to: UInt32(clamping: command.gap_ms), root: &root_gap_ms)
            notify(false)
        }
        if command.current_frame != 0 && command.current_frame <= gaps.count && command.current_frame - 1 != current_index {
            current_index = command.current_frame - 1
            has_time = false
            notify(true)
        }
        if command.action != 0 {
            let next = command.action - 1
            if state == Mode.stopped.rawValue && next != state { has_time = false }
            state = next
            current_loop = 0
            notify(false)
        }
        if command.loops != 0 {
            max_loops = command.loops - 1
            notify(false)
        }
    }

    mutating func edited(_ gaps: KittyFrameGaps, number: UInt32, gap: Int32) -> Bool {
        if gap != 0 { gaps.set(number - 1, to: UInt32(clamping: gap), root: &root_gap_ms) }
        guard number - 1 == current_index else { return false }
        has_time = false
        return true
    }

    mutating func removed(number: UInt32, remaining: UInt32, promotedGap: UInt32) -> Bool {
        if number == 1 { root_gap_ms = promotedGap }
        let removedIndex = number == 1 ? 0 : number - 2
        if current_index > remaining {
            current_index = remaining
        } else if current_index != removedIndex {
            if removedIndex < current_index { current_index -= 1 }
            return false
        }
        has_time = false
        return true
    }

    /// The renderer lends only visible, resident, playing animations with extra frames.
    /// A late tick advances one displayed frame. Gapless frames are skipped,
    /// loading animations park at the end, and a clock restart re-anchors time.
    mutating func tick(_ now: UInt64, gaps: KittyFrameGaps, changed: inout Bool) -> UInt64 {
        guard max_loops == 0 || current_loop < max_loops else { return 0 }
        let currentGap = gaps.get(current_index, root: root_gap_ms)
        if currentGap == 0 && !gaps.hasDisplayableFrame(root: root_gap_ms) { return 0 }
        if !has_time || shown_at > now { shown_at = now; has_time = true }
        let (deadline, overflow) = shown_at.addingReportingOverflow(UInt64(currentGap))
        let end = overflow ? UInt64.max : deadline
        if end > now { return end - now }

        var index = current_index
        while true {
            index = index + 1 == gaps.count ? 0 : index + 1
            if index == 0 {
                if state == Mode.loading.rawValue { return 0 }
                current_loop &+= 1
                if max_loops != 0 && current_loop >= max_loops { return 0 }
            }
            let gap = gaps.get(index, root: root_gap_ms)
            if gap != 0 {
                current_index = index
                shown_at = now
                changed = true
                return min(UInt64(gap), UInt64.max - now)
            }
        }
    }
}

// The table is stable for the duration of the renderer's tick. Idle and
// offscreen images require no intermediate list or allocation.
nonisolated extension KittyResidentImages {
    func tick(_ now: UInt64, generation: inout UInt64, dirty: inout Bool) -> UInt32 {
        var earliest: UInt32 = 0
        for word in 0..<((count + 63) / 64) {
            var indices = animated[word]
            while indices != 0 {
                let index = word * 64 + indices.trailingZeroBitCount
                indices &= indices - 1
                let image = records + index
                guard let animation = image.pointee.animation,
                      animation.pointee.playback.state != KittyPlayback.Mode.stopped.rawValue,
                      animation.pointee.frames.count != 0, image.pointee.metadata >> 2 != 0,
                      image.pointee.data.pixels != nil else { continue }
                let frames = animation.pointee.frames
                let gaps = KittyFrameGaps(extra: .init(first: frames.entries, count: UInt32(frames.count)))
                var changed = false
                let delay = animation.pointee.playback.tick(now, gaps: gaps, changed: &changed)
                if changed {
                    generation = ImageResidency.nextGeneration()
                    dirty = true
                    image.pointee.generation = generation
                }
                if delay != 0 && (earliest == 0 || delay < earliest) { earliest = UInt32(delay) }
            }
        }
        return earliest
    }
}
