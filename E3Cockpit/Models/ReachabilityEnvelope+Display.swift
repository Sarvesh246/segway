import Foundation

extension ReachabilityEnvelope {
    var dashed: Bool {
        switch boundary.provenance {
        case .estimated(let confidence, _): confidence < 0.6
        case .stale: true
        default: false
        }
    }
}
