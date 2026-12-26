import AppKit

@main @MainActor struct Checks {
    static func main() throws {
        let primary = CGRect(x:0,y:0,width:1280,height:800)
        for screen in [
            primary,
            CGRect(x:-1004,y:800,width:1720,height:720),
            CGRect(x:716,y:800,width:1720,height:720),
            CGRect(x:80,y:-1100,width:900,height:1100)
        ] {
            let desktop = CGRect(x:screen.minX,y:primary.height-screen.maxY,width:screen.width,height:screen.height)
            let visible = CGRect(x:screen.minX+50,y:screen.minY+7,width:screen.width-50,height:screen.height-37)
            let goal = DeskGeometry.workspace(screen:screen,visible:visible,bounds:desktop)
            precondition(goal.minY == desktop.minY+30 && goal.minX == desktop.minX+50)
            precondition(goal.size == visible.size)
            let point = DeskGeometry.bounded(CGPoint(x:-5000,y:5000),in:desktop)
            precondition(point == CGPoint(x:desktop.minX,y:desktop.maxY-1))
        }
        print("PASS window placement, menu and Dock insets, pointer bounds")

        // Policy only. Don't invoke a system command during verification.
        for action in SystemActions.supported {
            var request:[String:Any] = ["action":action,"stream":"current"]
            precondition(SystemActions.allowed(request,currentStream:"current",canControl:false) == nil)
            precondition(SystemActions.allowed(request,currentStream:"stale",canControl:true) == nil)
            if action == "sleep" {
                precondition(SystemActions.allowed(request,currentStream:"current",canControl:true) == nil)
                request["confirmed"] = true
            }
            precondition(SystemActions.allowed(request,currentStream:"current",canControl:true) == action)
        }
        precondition(SystemActions.allowed(["action":"unsupported","stream":"current"],currentStream:"current",canControl:true) == nil)
        print("PASS action whitelist, live control, display binding and sleep confirmation")

        let pair = Pairing(url:URL(string:"wss://example.invalid/v1")!,key:Wire.challenge())
        let server = Wire.challenge(), client = Wire.challenge()
        let host = try Wire(pair:pair,server:server,client:client,isHost:true)
        let phone = try Wire(pair:pair,server:server,client:client,isHost:false)
        let hello = try phone.event(["type":"hello"])
        let received = try host.readEvent(hello)
        precondition(received["type"] as? String == "hello")
        precondition((try? host.readEvent(hello)) == nil)
        for size in [1,1024,128*1024] {
            let original = Data(repeating:0xAF,count:size)
            let encoded = try host.seal(.video,original)
            let (channel,decoded) = try phone.open(encoded)
            precondition(channel == .video && decoded == original)
        }
        print("PASS ordered bidirectional messages, duplicate rejected")
    }
}
