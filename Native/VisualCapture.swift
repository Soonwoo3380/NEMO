import Foundation
import Vision
import ImageIO
import UniformTypeIdentifiers

enum VisualCapture {
    static func prepare(_ file:URL)->Map {
        autoreleasepool {
            let fd=open(file.path,O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK)
            guard fd>=0 else {return [:]}
            let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
            defer {try? handle.close()}
            var info=stat()
            guard fstat(fd,&info)==0,(info.st_mode & S_IFMT)==S_IFREG,info.st_size>0,info.st_size<32_000_000,
                  let bytes=try? handle.read(upToCount:Int(info.st_size)),bytes.count==info.st_size,
                  let source=CGImageSourceCreateWithData(bytes as CFData,nil),CGImageSourceGetCount(source)==1,
                  CGImageSourceGetStatus(source) == .statusComplete,
                  let type=CGImageSourceGetType(source) as String? else {return [:]}
            // The file is opened once. PNG and JPEG reach the agent byte-for-byte.
            let image:Data
            switch type {
            case UTType.png.identifier,UTType.jpeg.identifier:
                image=bytes
            case UTType.heic.identifier,UTType.heif.identifier,UTType.tiff.identifier:
                guard let photo=upright(source),let png=encode(photo,as:.png) else {return [:]}
                image=png
            default:return [:]
            }
            // OCR only supplements the photo for dates and verbatim evidence.
            let ocr=VNRecognizeTextRequest()
            ocr.recognitionLevel = .accurate
            ocr.recognitionLanguages=["ko-KR","en-US"]
            ocr.usesLanguageCorrection=true
            ocr.minimumTextHeight=0.005
            var text=""
            do {
                try VNImageRequestHandler(data:image,options:[:]).perform([ocr])
                text=(ocr.results ?? []).compactMap{$0.topCandidates(1).first?.string}.joined(separator:"\n")
            } catch { /* The original is sufficient even if Vision fails. */ }
            return ["image":image.base64EncodedString(),"text":text]
        }
    }

    private static func upright(_ source:CGImageSource)->CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source,0,[
            kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true
        ] as CFDictionary)
    }

    private static func encode(_ image:CGImage,as type:UTType)->Data? {
        let buffer=NSMutableData()
        guard let dst=CGImageDestinationCreateWithData(buffer,type.identifier as CFString,1,nil) else {return nil}
        CGImageDestinationAddImage(dst,image,nil)
        guard CGImageDestinationFinalize(dst),buffer.length<32_000_000 else {return nil}
        return buffer as Data
    }

    // Zoom is a separate, agent-requested view. It never replaces the full input.
    static func crop(_ original:Data,_ box:[Int])->Data? {
        guard box.count==4,box.allSatisfy({(0...1000).contains($0)}),
              box[2]-box[0]>=25,box[3]-box[1]>=25,original.count<32_000_000,
              let source=CGImageSourceCreateWithData(original as CFData,nil),
              let image=upright(source) else {return nil}
        let sx=CGFloat(image.width)/1000,sy=CGFloat(image.height)/1000
        let rect=CGRect(x:CGFloat(box[0])*sx,y:CGFloat(box[1])*sy,
                        width:CGFloat(box[2]-box[0])*sx,height:CGFloat(box[3]-box[1])*sy)
        guard let selection=image.cropping(to:rect.integral) else {return nil}
        let scale=min(3,1536/CGFloat(max(selection.width,selection.height)))
        let w=max(1,Int((CGFloat(selection.width)*scale).rounded()))
        let h=max(1,Int((CGFloat(selection.height)*scale).rounded()))
        guard let rgb=CGColorSpace(name:CGColorSpace.sRGB),
              let c=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,space:rgb,
                              bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else {return nil}
        let frame=CGRect(x:0,y:0,width:w,height:h)
        c.setFillColor(gray:1,alpha:1)
        c.fill(frame)
        c.interpolationQuality = .high
        c.draw(selection,in:frame)
        guard let detail=c.makeImage() else {return nil}
        return encode(detail,as:.jpeg)
    }
}

func checkVisualCapture(_ path:URL)->Map {
    let w=3200,h=1600
    let c=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,
                    space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.setFillColor(gray:1,alpha:1)
    c.fill(CGRect(x:0,y:0,width:w,height:h))
    c.setFillColor(red:0.9,green:0.2,blue:0.1,alpha:1)
    c.fill(CGRect(x:0,y:0,width:w/4,height:h))
    let scene=c.makeImage()!
    for type:UTType in [.jpeg,.tiff,.png] {
        let dst=CGImageDestinationCreateWithURL(path as CFURL,type.identifier as CFString,1,nil)!
        CGImageDestinationAddImage(dst,scene,nil)
        precondition(CGImageDestinationFinalize(dst))
        let original=try! Data(contentsOf:path)
        let prepared=VisualCapture.prepare(path)
        let output=Data(base64Encoded:prepared.str("image"))!
        let decoded=CGImageSourceCreateWithData(output as CFData,nil)!
        let frame=CGImageSourceCreateImageAtIndex(decoded,0,nil)!
        precondition(frame.width==w && frame.height==h)
        if type == .tiff {
            precondition(CGImageSourceGetType(decoded) as String? == UTType.png.identifier)
        } else {
            precondition(output==original)
        }
        if type == .png {return prepared}
    }
    preconditionFailure()
}
