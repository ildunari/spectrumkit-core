import Foundation

/// The outcome of ``EvidenceBundle/verify(files:project:)``.
public struct EvidenceVerification: Sendable, Hashable, Codable {
    public enum Status: String, Sendable, Hashable, Codable {
        /// The hash is the one recorded.
        case match
        /// The bytes differ from the ones recorded.
        case mismatch
        /// A recorded file is not there.
        case missing
        /// An input whose bytes the bundle does not carry and that was not checked
        /// against a project (a shared report).
        case notIncluded
        /// A file in the folder that checksums.json does not list.
        case notListed
    }

    public struct FileCheck: Sendable, Hashable, Codable {
        public var path: String
        public var status: Status
        public var expected: String?
        public var found: String?
    }

    public struct InputCheck: Sendable, Hashable, Codable {
        public var inputID: String
        public var fileName: String
        /// "bundle" (the copy inside the bundle), "project" (the given project's
        /// stored original) or "none".
        public var against: String
        public var status: Status
        public var expected: String
        public var found: String?
    }

    /// True when no listed file or checked input is missing or changed.
    public var verified = false
    public var files: [FileCheck] = []
    public var inputs: [InputCheck] = []
    public var notes: [String] = []

    public init() {}
}
