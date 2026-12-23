/// Plain names for the settings the audit tries to change (`writeTestCodes`), for its report.
/// Any other setting is listed by its code.
extension SonyPropertyAudit {
    static let propertyNames: [UInt16: String] = [
        0x5005: "White balance",
        0x5007: "Aperture",
        0x500A: "Focus mode",
        0x500B: "Metering",
        0x5010: "Exposure compensation",
        0x5013: "Drive mode",
        0xD201: "Dynamic range",
        0xD203: "Image size",
        0xD20D: "Shutter speed",
        0xD20F: "Color temperature",
        0xD211: "Aspect ratio",
        0xD21E: "ISO",
        0xD222: "Where photos are saved",
        0xD240: "Creative style",
        0xD252: "JPEG quality",
        0xD253: "File format",
        0xD268: "Size of the copy sent to the host",
        0xD269: "Format of the copy sent to the host",
    ]
}
