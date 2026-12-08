import AudioToolbox

extension SFXIOEngine {
    /// Exchanges the plugins of slots `a` and `b` (`blocks` and `bypass` are what each slot
    /// holds now). One plugin must never sit in two slots, not even for one IO cycle, so `b`
    /// is emptied first; each setRenderBlock returns once the IO thread has left the chain.
    /// During the exchange the plugin of `a` can be skipped for an IO cycle or two.
    func swapSlots(_ a: Int, _ b: Int, blocks: (AURenderBlock?, AURenderBlock?), bypass: (Bool, Bool),
                   maximumFrames: AUAudioFrameCount) {
        _ = setRenderBlock(nil, forSlot: UInt(b), maximumFrames: 0)
        setBypass(bypass.1, forSlot: UInt(a))
        _ = setRenderBlock(blocks.1, forSlot: UInt(a), maximumFrames: maximumFrames)
        setBypass(bypass.0, forSlot: UInt(b))
        _ = setRenderBlock(blocks.0, forSlot: UInt(b), maximumFrames: maximumFrames)
    }
}
