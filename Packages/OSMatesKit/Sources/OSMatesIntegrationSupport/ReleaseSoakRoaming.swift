import Foundation
import OSMatesDomain

// The release soak's roaming phase (ADR-0118 point 3, ADR-0260 point 18): a Debian machine on the engine roams through
// a store in MinIO, which Docker runs for the phase on 127.0.0.1 alone. In two runs the guest writes, then frees, what
// it holds on its disk; a checkpoint while it runs and the checkpoint after each clean stop must each compare the
// engine's marks with every chunk, as a beta or a build without a release date does at every checkpoint, and find none
// missed.
extension ReleaseSoakPlan {
    public enum Roaming {
        public static let image = "debian-13"
        public static let memory = "2G"
        public static let disk = "8G"
        // Chainguard's MinIO, pinned by its digest.
        public static let minio =
            "cgr.dev/chainguard/minio@sha256:d55f7d1f66811a6c43e045dcbda56809e1d7517af3e873db801970799a4a30b1"
        public static let bucket = "osmates-soak"
        public static let region = "us-east-1"
        public static let file = "/var/tmp/osmates-soak-roaming"
        public static let writtenBytes = 64 << 20
        // A checkpoint reads every chunk of the disk, the store on the same Mac.
        public static let checkpoint = Duration.seconds(600)

        public enum Step: String, Codable, Hashable, Sendable, CaseIterable {
            // A checkpoint of the running machine, which takes the worker's marks as the disks were cloned.
            case running
            // The one after the run's clean stop, from the marks the worker left, those of before the first among them.
            case stopped
            // The one after a second run that freed what the first wrote, and trimmed the file system.
            case freed
        }

        public struct Taken: Hashable, Sendable {
            public var step: Step
            // Nil where it didn't end.
            public var sequence: UInt64?

            public init(_ step: Step, _ sequence: UInt64?) {
                self.step = step
                self.sequence = sequence
            }
        }

        public struct Miss: Hashable, Sendable {
            public var sequence: UInt64
            public var chunks: String

            public init(sequence: UInt64, chunks: String) {
                self.sequence = sequence
                self.chunks = chunks
            }
        }

        // A finding for each miss of the trail, and for each checkpoint that didn't end or, of a build that compares
        // each one, that the log doesn't say compared every chunk.
        public static func judge(
            _ taken: [Taken], of machine: String, comparedEvery: Int, log: String, missed: [Miss]
        ) -> [Finding] {
            var findings = missed.map {
                Finding(.roaming, "\(machine)'s checkpoint \($0.sequence) found chunks the marks missed: \($0.chunks)")
            }
            for checkpoint in taken {
                guard let sequence = checkpoint.sequence else {
                    findings.append(Finding(.roaming, "\(machine)'s \(checkpoint.step.rawValue) checkpoint didn't end"))
                    continue
                }
                guard comparedEvery == 1, !missed.contains(where: { $0.sequence == sequence }),
                    !log.contains(RoamingMarksComparison.opening(machine: machine, sequence: sequence))
                else { continue }
                findings.append(
                    Finding(
                        .roaming,
                        "\(machine)'s \(checkpoint.step.rawValue) checkpoint \(sequence) compared no marks of the engine"
                    ))
            }
            return findings
        }
    }
}
