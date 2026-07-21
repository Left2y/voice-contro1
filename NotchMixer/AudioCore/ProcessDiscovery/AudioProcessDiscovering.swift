protocol AudioProcessDiscovering {
    func discoverProcesses() throws -> [AudioProcessSnapshot]
}
