import AppKit
import CryptoKit

/// Follow the destination chosen by macOS without writing any system preferences.
enum ScreenshotLocation {
    static func directory(_ setting:String?) -> URL {
        if let value=setting, !value.isEmpty {
            if value.hasPrefix("file:"), let url=URL(string:value), url.isFileURL {
                return url.standardizedFileURL
            }
            let path=(value as NSString).expandingTildeInPath
            if path.hasPrefix("/") {
                return URL(fileURLWithPath:path,isDirectory:true).standardizedFileURL
            }
        }
        return FileManager.default.urls(for:.desktopDirectory,in:.userDomainMask)[0]
    }

    static func current() -> URL {
        let location=CFPreferencesCopyAppValue("location" as CFString,
                                              "com.apple.screencapture" as CFString)
        return directory(location as? String)
    }
}

struct ScreenshotFile {
    let url:URL
    let stamp:String
    let created:Date

    static func marker(_ url:URL) -> Bool {
        let key="com.apple.metadata:kMDItemIsScreenCapture"
        let length=getxattr(url.path,key,nil,0,0,XATTR_NOFOLLOW)
        guard length>0,length<=512 else {return false}
        var data=Data(count:length)
        let size=data.withUnsafeMutableBytes {
            getxattr(url.path,key,$0.baseAddress,length,0,XATTR_NOFOLLOW)
        }
        guard size==length else {return false}
        let value=try? PropertyListSerialization.propertyList(from:data,format:nil)
        if let flag=value as? NSNumber {return flag.boolValue}
        let flag=(value as? String) ?? String(data:data,encoding:.utf8)
        return ["1","true","yes"].contains(flag?.lowercased() ?? "")
    }

    static func candidates(in directory:URL, since:Date, now:Date=Date(),
                           excluding:Set<String>, replay:String?=nil) throws -> [Self] {
        let keys:Set<URLResourceKey>=[.creationDateKey,.contentModificationDateKey,
                                     .isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]
        let files=try FileManager.default.contentsOfDirectory(at:directory,
            includingPropertiesForKeys:Array(keys),options:.skipsHiddenFiles)
        var result=[Self]()
        var selected=Set<String>()
        for url in files {
            guard ["png","jpeg","jpg","heic","heif","tif","tiff"].contains(url.pathExtension.lowercased()),
                  let meta=try? url.resourceValues(forKeys:keys),meta.isRegularFile==true,
                  meta.isSymbolicLink != true,let bytes=meta.fileSize,bytes>0,bytes<32_000_000,
                  let created=meta.creationDate,let modified=meta.contentModificationDate,
                  now.timeIntervalSince(modified)>=0.65,
                  replay != nil || (created>=since && modified>=since) else {continue}
            // Only OS-tagged screenshots, never an ordinary file with a screenshot-like name.
            guard marker(url),let info=try? FileManager.default.attributesOfItem(atPath:url.path),
                  let disk=info[.systemNumber] as? NSNumber,
                  let inode=info[.systemFileNumber] as? NSNumber else {continue}
            let identity="\(disk):\(inode):\(created.timeIntervalSinceReferenceDate)"
            let stamp=SHA256.hash(data:Data(identity.utf8)).description
            if let target=replay {
                let legacy=SHA256.hash(data:Data("\(url.lastPathComponent)\(modified.timeIntervalSince1970)".utf8)).description
                if stamp==target || legacy==target {return [Self(url:url,stamp:target,created:created)]}
                continue
            }
            guard !excluding.contains(stamp),selected.insert(stamp).inserted else {continue}
            result.append(Self(url:url,stamp:stamp,created:created))
        }
        return Array(result.sorted{$0.created<$1.created}.prefix(12))
    }
}

/// Directory notifications handle new files. A slow poll in Desk covers late
/// metadata, a missed event, a moved directory and changes to the system target.
@MainActor final class ScreenshotMonitor {
    private var source:DispatchSourceFileSystemObject?
    private var pending:DispatchWorkItem?
    private(set) var directory:URL?
    private(set) var events=0

    func watch(_ url:URL, onChange:@escaping @MainActor ()->Void) {
        guard directory?.path != url.path || source==nil else {return}
        stop()
        let fd=open(url.path,O_EVTONLY|O_DIRECTORY|O_CLOEXEC)
        guard fd>=0 else {return}
        let observer=DispatchSource.makeFileSystemObjectSource(fileDescriptor:fd,
            eventMask:[.write,.rename,.delete,.revoke],queue:.main)
        observer.setCancelHandler{close(fd)}
        observer.setEventHandler { [weak self] in
            guard let self,let current=self.source,self.directory==url else {return}
            self.events+=1
            if !current.data.intersection([.rename,.delete,.revoke]).isEmpty {
                self.stop()
                return
            }
            self.pending?.cancel()
            let task=DispatchWorkItem {onChange()}
            self.pending=task
            DispatchQueue.main.asyncAfter(deadline:.now()+0.85,execute:task)
        }
        directory=url
        source=observer
        observer.resume()
    }

    func stop(){
        pending?.cancel()
        pending=nil
        source?.cancel()
        source=nil
        directory=nil
    }

    deinit {
        pending?.cancel()
        source?.cancel()
    }
}
