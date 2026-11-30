import Foundation

// Portable .kelvin package: stored ZIP entries, CRC32, no compression or path extraction.
// Import is intentionally restricted to the two canonical entries, plus readable Markdown.
struct MemoryPackage {
    private struct Manifest: Codable { let format:String; let version:Int; let created:Date }
    private static let manifestPath="manifest.json", archivePath="memory.json", summaryPath="README.md"
    private static let limit=25_000_000
    static func encode(_ archive:Archive) throws -> Data {
        try archive.validate();let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
        let manifest=try encoder.encode(Manifest(format:"kelvin.memory",version:1,created:Date()))
        let memory=try encoder.encode(archive)
        let summary=Data("# kelvin. memory\n\nVersion 1 · Open memory package\n\n`memory.json` contains conversations, preferences, workspace IDs and memory records. This export is not encrypted. Vault credentials are not included.\n".utf8)
        return try zip([(manifestPath,manifest),(archivePath,memory),(summaryPath,summary)])
    }
    static func decode(_ data:Data) throws -> Archive {
        guard data.count<=limit else{throw DomainError.tooLarge}
        // Backward compatible with explicitly exported JSON snapshots.
        if data.first==123 || data.first==10 || data.first==32 { let a=try JSONDecoder().decode(Archive.self,from:data);try a.validate();return a }
        let files=try unzip(data);guard let manifest=files[manifestPath],let memory=files[archivePath] else{throw DomainError.invalidArchive}
        let m=try JSONDecoder().decode(Manifest.self,from:manifest);guard m.format=="kelvin.memory",m.version==1 else{throw DomainError.invalidArchive}
        let a=try JSONDecoder().decode(Archive.self,from:memory);try a.validate();return a
    }
    private static func crc(_ bytes:Data) -> UInt32 {
        var crc:UInt32=0xffffffff
        for byte in bytes {crc ^= UInt32(byte);for _ in 0..<8{crc=(crc>>1) ^ ((crc&1)==1 ? 0xedb88320:0)}}
        return crc ^ 0xffffffff
    }
    private static func zip(_ files:[(String,Data)]) throws -> Data {
        var out=Data(), central=Data()
        for (name,payload) in files {
            guard payload.count<=limit,out.count+payload.count+256<=limit else{throw DomainError.tooLarge}
            let n=Data(name.utf8),offset=UInt32(out.count),len=UInt32(payload.count),hash=crc(payload)
            out.u32(0x04034b50);out.u16(20);out.u16(0);out.u16(0);out.u16(0);out.u16(0x21);out.u32(hash);out.u32(len);out.u32(len);out.u16(UInt16(n.count));out.u16(0);out.append(n);out.append(payload)
            central.u32(0x02014b50);central.u16(20);central.u16(20);central.u16(0);central.u16(0);central.u16(0);central.u16(0x21);central.u32(hash);central.u32(len);central.u32(len);central.u16(UInt16(n.count));central.u16(0);central.u16(0);central.u16(0);central.u16(0);central.u32(0);central.u32(offset);central.append(n)
        }
        let start=UInt32(out.count);out.append(central);out.u32(0x06054b50);out.u16(0);out.u16(0);out.u16(UInt16(files.count));out.u16(UInt16(files.count));out.u32(UInt32(central.count));out.u32(start);out.u16(0)
        guard out.count<=limit else{throw DomainError.tooLarge};return out
    }
    private static func unzip(_ data:Data) throws -> [String:Data] {
        guard data.count>=22 else{throw DomainError.invalidArchive};let end=data.count-22
        guard data.get32(end)==0x06054b50,data.get16(end+4)==0,data.get16(end+6)==0,data.get16(end+20)==0 else{throw DomainError.invalidArchive}
        let count=Int(data.get16(end+10)),start=Int(data.get32(end+16)),size=Int(data.get32(end+12))
        guard count==3,data.get16(end+8)==3,start<=end,size==end-start else{throw DomainError.invalidArchive}
        var cursor=start,localCursor=0,files:[String:Data]=[:]
        for _ in 0..<count {
            guard cursor<=end-46,data.get32(cursor)==0x02014b50,data.get16(cursor+8)==0,data.get16(cursor+10)==0 else{throw DomainError.invalidArchive}
            let crc32=data.get32(cursor+16),compressed=Int(data.get32(cursor+20)),length=Int(data.get32(cursor+24)),nameLen=Int(data.get16(cursor+28)),extra=Int(data.get16(cursor+30)),comment=Int(data.get16(cursor+32)),offset=Int(data.get32(cursor+42))
            guard extra==0,comment==0,compressed==length,nameLen>0,nameLen<=80,cursor+46+nameLen<=end,offset==localCursor,offset<=start-30 else{throw DomainError.invalidArchive}
            let nameData=data.subdata(in:cursor+46..<cursor+46+nameLen);guard let name=String(data:nameData,encoding:.utf8),[manifestPath,archivePath,summaryPath].contains(name),files[name]==nil else{throw DomainError.invalidArchive}
            guard data.get32(offset)==0x04034b50,data.get16(offset+6)==0,data.get16(offset+8)==0,data.get32(offset+14)==crc32,data.get32(offset+18)==UInt32(length),data.get32(offset+22)==UInt32(length),Int(data.get16(offset+26))==nameLen,data.get16(offset+28)==0 else{throw DomainError.invalidArchive}
            let payloadStart=offset+30+nameLen;guard payloadStart<=start,length<=start-payloadStart,data.subdata(in:offset+30..<payloadStart)==nameData else{throw DomainError.invalidArchive}
            let payload=data.subdata(in:payloadStart..<payloadStart+length);guard crc(payload)==crc32 else{throw DomainError.invalidArchive};files[name]=payload;localCursor=payloadStart+length;cursor += 46+nameLen
        }
        guard cursor==end,localCursor==start else{throw DomainError.invalidArchive};return files
    }
}
private extension Data {
    mutating func u16(_ x:UInt16){append(UInt8(truncatingIfNeeded:x));append(UInt8(truncatingIfNeeded:x>>8))}
    mutating func u32(_ x:UInt32){u16(UInt16(truncatingIfNeeded:x));u16(UInt16(truncatingIfNeeded:x>>16))}
    func get16(_ p:Int)->UInt16{UInt16(self[startIndex+p]) | UInt16(self[startIndex+p+1])<<8}
    func get32(_ p:Int)->UInt32{UInt32(get16(p)) | UInt32(get16(p+2))<<16}
}
