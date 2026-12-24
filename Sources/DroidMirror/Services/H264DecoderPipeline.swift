import AVFoundation
import CoreMedia
import Foundation

/// Extracts Annex-B NAL units from H.264 byte streams.
public enum H264AnnexBParser {
    /// Splits an Annex-B buffer (3-byte `00 00 01` or 4-byte `00 00 00 01` start codes) into raw NAL units.
    public static func extractNALUnits(from data: Data) -> [Data] {
        let bytes = [UInt8](data)
        let count = bytes.count
        guard count >= 4 else { return [] }

        var startOffsets: [Int] = []
        var i = 0
        while i + 2 < count {
            if bytes[i] == 0x00 && bytes[i + 1] == 0x00 {
                if i + 3 < count && bytes[i + 2] == 0x00 && bytes[i + 3] == 0x01 {
                    startOffsets.append(i + 4)
                    i += 4
                    continue
                } else if bytes[i + 2] == 0x01 {
                    startOffsets.append(i + 3)
                    i += 3
                    continue
                }
            }
            i += 1
        }

        guard !startOffsets.isEmpty else {
            return [data]
        }

        var units: [Data] = []
        units.reserveCapacity(startOffsets.count)

        for idx in 0..<startOffsets.count {
            let nalStart = startOffsets[idx]
            let nalEnd: Int
            if idx + 1 < startOffsets.count {
                // Walk back past the next start code (3 or 4 bytes).
                let nextPayloadStart = startOffsets[idx + 1]
                if nextPayloadStart >= 4 && bytes[nextPayloadStart - 4] == 0x00 && bytes[nextPayloadStart - 3] == 0x00 && bytes[nextPayloadStart - 2] == 0x00 && bytes[nextPayloadStart - 1] == 0x01 {
                    nalEnd = nextPayloadStart - 4
                } else {
                    nalEnd = nextPayloadStart - 3
                }
            } else {
                nalEnd = count
            }

            if nalEnd > nalStart {
                units.append(Data(bytes[nalStart..<nalEnd]))
            }
        }
        return units
    }

    /// Converts a list of raw NAL units into AVCC length-prefixed payload (4-byte Big-Endian length + NAL).
    public static func makeAVCCPayload(from nalUnits: [Data]) -> Data {
        var total = 0
        for nal in nalUnits {
            total += 4 + nal.count
        }
        var output = Data()
        output.reserveCapacity(total)
        for nal in nalUnits {
            var lengthBE = UInt32(nal.count).bigEndian
            withUnsafeBytes(of: &lengthBE) { output.append(contentsOf: $0) }
            output.append(nal)
        }
        return output
    }
}

/// Hardware-accelerated H.264 decoder feeding an `AVSampleBufferDisplayLayer`.
public final class H264DecoderPipeline: @unchecked Sendable {
    private weak var displayLayer: AVSampleBufferDisplayLayer?
    private var spsData: Data?
    private var ppsData: Data?
    private var formatDescription: CMVideoFormatDescription?
    private let lock = NSLock()

    public init(displayLayer: AVSampleBufferDisplayLayer? = nil) {
        self.displayLayer = displayLayer
    }

    public func attach(displayLayer: AVSampleBufferDisplayLayer) {
        lock.lock()
        self.displayLayer = displayLayer
        lock.unlock()
    }

    public func reset() {
        lock.lock()
        spsData = nil
        ppsData = nil
        formatDescription = nil
        let layer = displayLayer
        lock.unlock()

        if let layer {
            DispatchQueue.main.async {
                layer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
            }
        }
    }

    public func processPacket(data: Data, isConfig: Bool, isKeyFrame: Bool, ptsMicroseconds: UInt64) {
        let nals = H264AnnexBParser.extractNALUnits(from: data)
        guard !nals.isEmpty else { return }

        var frameNALs: [Data] = []
        var parametersUpdated = false

        lock.lock()
        for nal in nals {
            guard let header = nal.first else { continue }
            let nalType = header & 0x1F
            switch nalType {
            case 7: // SPS
                if spsData != nal {
                    spsData = nal
                    parametersUpdated = true
                }
            case 8: // PPS
                if ppsData != nal {
                    ppsData = nal
                    parametersUpdated = true
                }
            case 9: // AUD - skip
                break
            default:
                frameNALs.append(nal)
            }
        }

        if parametersUpdated || formatDescription == nil {
            rebuildFormatDescriptionLocked()
        }
        let desc = formatDescription
        let layer = displayLayer
        lock.unlock()

        if isConfig && frameNALs.isEmpty {
            return
        }

        guard let desc, let layer, !frameNALs.isEmpty else { return }

        let avccData = H264AnnexBParser.makeAVCCPayload(from: frameNALs)
        guard let sampleBuffer = createSampleBuffer(
            avccData: avccData,
            formatDescription: desc,
            ptsMicroseconds: ptsMicroseconds,
            isKeyFrame: isKeyFrame
        ) else {
            return
        }

        DispatchQueue.main.async {
            let renderer = layer.sampleBufferRenderer
            if renderer.status == .failed {
                renderer.flush()
            }
            if renderer.isReadyForMoreMediaData {
                renderer.enqueue(sampleBuffer)
            } else {
                // Keep ultra-low latency: enqueue anyway for live display.
                renderer.enqueue(sampleBuffer)
            }
        }
    }

    private func rebuildFormatDescriptionLocked() {
        guard let sps = spsData, let pps = ppsData else { return }
        var newDesc: CMVideoFormatDescription?
        let status: OSStatus = sps.withUnsafeBytes { spsBuf in
            pps.withUnsafeBytes { ppsBuf in
                guard let spsPtr = spsBuf.bindMemory(to: UInt8.self).baseAddress,
                      let ppsPtr = ppsBuf.bindMemory(to: UInt8.self).baseAddress else {
                    return -1
                }
                let pointers: [UnsafePointer<UInt8>] = [spsPtr, ppsPtr]
                let sizes: [Int] = [sps.count, pps.count]
                return pointers.withUnsafeBufferPointer { ptrBuf in
                    sizes.withUnsafeBufferPointer { sizeBuf in
                        CMVideoFormatDescriptionCreateFromH264ParameterSets(
                            allocator: kCFAllocatorDefault,
                            parameterSetCount: 2,
                            parameterSetPointers: ptrBuf.baseAddress!,
                            parameterSetSizes: sizeBuf.baseAddress!,
                            nalUnitHeaderLength: 4,
                            formatDescriptionOut: &newDesc
                        )
                    }
                }
            }
        }
        if status == noErr, let newDesc {
            formatDescription = newDesc
        }
    }

    private func createSampleBuffer(
        avccData: Data,
        formatDescription: CMVideoFormatDescription,
        ptsMicroseconds: UInt64,
        isKeyFrame: Bool
    ) -> CMSampleBuffer? {
        var blockBuffer: CMBlockBuffer?
        let dataCount = avccData.count
        let createStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: dataCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: dataCount,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard createStatus == kCMBlockBufferNoErr, let blockBuffer else { return nil }

        let replaceStatus = avccData.withUnsafeBytes { rawBuf -> OSStatus in
            guard let base = rawBuf.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: dataCount
            )
        }
        guard replaceStatus == kCMBlockBufferNoErr else { return nil }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: CMTimeValue(ptsMicroseconds), timescale: 1_000_000),
            decodeTimeStamp: .invalid
        )
        var sampleSize = dataCount
        var sampleBuffer: CMSampleBuffer?
        let sampleStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDescription,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard sampleStatus == noErr, let sampleBuffer else { return nil }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
            if !isKeyFrame {
                CFDictionarySetValue(
                    dict,
                    Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                    Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
                )
            }
        }
        return sampleBuffer
    }
}
