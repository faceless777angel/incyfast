import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let root = URL(fileURLWithPath: "App/Assets.xcassets",isDirectory:true)
let icons = root.appendingPathComponent("AppIcon.appiconset")
try FileManager.default.createDirectory(at:icons,withIntermediateDirectories:true)
let top = #"{"info":{"author":"xcode","version":1}}"#
try Data(top.utf8).write(to:root.appendingPathComponent("Contents.json"))
let meta = #"{"images":[{"filename":"Veya.png","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"author":"xcode","version":1}}"#
try Data(meta.utf8).write(to:icons.appendingPathComponent("Contents.json"))
let canvas = CGContext(data:nil,width:1024,height:1024,bitsPerComponent:8,bytesPerRow:0,
                       space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
canvas.setFillColor(red:0.045,green:0.05,blue:0.062,alpha:1)
canvas.fill(CGRect(x:0,y:0,width:1024,height:1024))
canvas.setLineJoin(.round)
canvas.setLineCap(.round)
canvas.setLineWidth(96)
canvas.setStrokeColor(red:0.59,green:0.98,blue:0.78,alpha:1)
canvas.move(to:CGPoint(x:205,y:725))
canvas.addLine(to:CGPoint(x:506,y:227))
canvas.addLine(to:CGPoint(x:822,y:759))
canvas.strokePath()
canvas.setLineWidth(62)
canvas.move(to:CGPoint(x:435,y:730))
canvas.addLine(to:CGPoint(x:506,y:610))
canvas.addLine(to:CGPoint(x:580,y:730))
canvas.strokePath()
let dest=CGImageDestinationCreateWithURL(icons.appendingPathComponent("Veya.png") as CFURL,UTType.png.identifier as CFString,1,nil)!
CGImageDestinationAddImage(dest,canvas.makeImage()!,nil)
precondition(CGImageDestinationFinalize(dest))
