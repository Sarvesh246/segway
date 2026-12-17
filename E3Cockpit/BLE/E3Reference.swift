// Pin the read-only samples cross-checked on the parked E3 Pro.
// Each active key also validates board, index and response size.
enum E3Reference {
    static func matches(_ row: RegisterRow) -> Bool {
        switch (row.metric, row.address, row.verification.before_hex) {
        case ("soc", "0x20B4", "6100"): true
        case ("speed", "0x20B5", "0000"): true
        case ("voltage", "0x078C", "1610"): true
        case ("cell_group_voltages", "0x07A0", "1a10171014101710141016101410171014101510000000000000"): true
        default: false
        }
    }
}
