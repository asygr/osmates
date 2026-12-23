// The account service's names.
extension TeamMacReport {
    public enum CodingKeys: String, CodingKey {
        case id, app, edition
        case macOS = "macos"
        case model
        case memoryGiB = "memory_gib"
        case libraryFreeGB = "library_free_gb"
        case secureEnclave = "secure_enclave"
        case managedKeys = "managed_keys"
        case managedProblems = "managed_problems"
        case auditExport = "audit_export"
        case ephemeralMachines = "ephemeral_machines"
        case machines
    }
}

extension TeamMacReport.Machine {
    public enum CodingKeys: String, CodingKey {
        case id, system, version, source
        case catalogImage = "catalog_image"
        case image, egress, shares, clipboard, sandbox, cpus
        case memoryMiB = "memory_mib"
        case diskGiB = "disk_gib"
    }
}
