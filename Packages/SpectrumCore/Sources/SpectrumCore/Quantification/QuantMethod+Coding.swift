import Foundation

extension QuantMethod {
    private enum CodingKeys: String, CodingKey {
        case id, name, version, analyte, concentrationUnit, model, date
        case formatVersion, validatedModel, preprocessing
    }

    /// Format 2 intentionally uses a different model key. Older builds cannot
    /// silently drop the contract and still predict with the coefficients.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let format = try c.decodeIfPresent(Int.self, forKey: .formatVersion) ?? 1
        guard (1...2).contains(format) else {
            throw DecodingError.dataCorruptedError(forKey: .formatVersion, in: c, debugDescription: "Unsupported quantification method format \(format).")
        }
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        version = try c.decode(Int.self, forKey: .version)
        analyte = try c.decode(String.self, forKey: .analyte)
        concentrationUnit = try c.decode(String.self, forKey: .concentrationUnit)
        date = try c.decode(Date.self, forKey: .date)
        if format == 2 {
            model = try c.decode(Model.self, forKey: .validatedModel)
            preprocessing = try c.decode(QuantPreprocessing.self, forKey: .preprocessing)
        } else {
            guard !c.contains(.preprocessing), !c.contains(.validatedModel) else {
                throw DecodingError.dataCorruptedError(forKey: .formatVersion, in: c, debugDescription: "A preprocessing contract requires method format 2.")
            }
            model = try c.decode(Model.self, forKey: .model)
            preprocessing = nil
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(version, forKey: .version)
        try c.encode(analyte, forKey: .analyte)
        try c.encode(concentrationUnit, forKey: .concentrationUnit)
        try c.encode(date, forKey: .date)
        if let preprocessing {
            try c.encode(2, forKey: .formatVersion)
            try c.encode(model, forKey: .validatedModel)
            try c.encode(preprocessing, forKey: .preprocessing)
        } else {
            try c.encode(model, forKey: .model)
        }
    }
}
