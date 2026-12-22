import Foundation
import OSMatesContractRules

let usage = """
    usage: contract-check check|rules|enumerations|unimplemented <document> <output>
           contract-check compare <old document> <new document>
           contract-check comparable <document> <output>
    """
let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count == 3 else {
    print(usage)
    exit(64)
}
let (command, first, second) = (arguments[0], arguments[1], arguments[2])

func contract(_ path: String) throws -> Contract {
    try Contract(yaml: String(contentsOf: URL(filePath: path), encoding: .utf8))
}

func stop(at faults: [String], in path: String) {
    for fault in faults { print("\(path):1: error: \(fault)") }
    if !faults.isEmpty { exit(1) }
}

if command == "compare" {
    let new = try contract(second)
    stop(at: try new.faults + new.breaks(from: contract(first)), in: second)
    exit(0)
}
let document = try contract(first)
// Without the rules, which may be newer than a released document.
if command == "comparable" {
    try document.comparable().write(to: URL(filePath: second), options: .atomic)
    exit(0)
}
stop(at: document.faults, in: first)
let source: String
switch command {
case "check": source = Contract.checkedSource(path: first)
case "rules": source = document.rulesSource
case "enumerations": source = document.openEnumerationsSource
case "unimplemented": source = document.unimplementedSource
default:
    print(usage)
    exit(64)
}
try source.write(to: URL(filePath: second), atomically: true, encoding: .utf8)
