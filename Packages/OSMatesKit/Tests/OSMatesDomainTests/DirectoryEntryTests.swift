import Darwin
import OSMatesDomain
import Testing

struct DirectoryEntryTests {
    // A record at the end of its memory, as readdir's last one can be: a copy of d_name's 1,024 bytes would end the
    // process here.
    @Test func readsANameThatEndsWithItsMemory() throws {
        let page = Int(getpagesize())
        let memory = try #require(mmap(nil, page * 2, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0))
        try #require(memory != MAP_FAILED)
        defer { munmap(memory, page * 2) }
        try #require(mprotect(memory + page, page, PROT_NONE) == 0)
        let name = Array("Windows 11.pvm".utf8)
        let nameOffset = try #require(MemoryLayout<dirent>.offset(of: \.d_name))
        let lengthOffset = try #require(MemoryLayout<dirent>.offset(of: \.d_namlen))
        let alignment = MemoryLayout<dirent>.alignment
        let length = (nameOffset + name.count + 1 + alignment - 1) / alignment * alignment
        let record = memory + page - length
        record.storeBytes(of: UInt16(name.count), toByteOffset: lengthOffset, as: UInt16.self)
        (record + nameOffset).copyMemory(from: name, byteCount: name.count)

        #expect(Array(record.assumingMemoryBound(to: dirent.self).nameBytes) == name)
    }
}
