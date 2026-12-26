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

        let first = Pairing(url: URL(string:"wss://desk.example.com/pocketdesk/v1")!, key: Wire.challenge())
        let second = Pairing(url: URL(string:"wss://desk.example.com/pocketdesk/v1/studio")!, key: Wire.challenge())
        var library = try MacLibrary.decode(JSONEncoder().encode(first), legacyName:"Laptop", legacyDisplay:"external")
        let laptopID = library.selectedID!
        precondition(library.selected?.title == "Laptop" && library.selected?.preferredDisplay == "external")
        let studioID = try library.upsert(second)
        precondition(laptopID != studioID && library.macs.count == 2)
        precondition(library.selected?.pair.key == second.key && library.selected?.preferredDisplay == nil)
        library.authenticated(studioID, name:"Mac mini")
        library.rename(studioID, to:"  Studio  ")
        library.rememberDisplay("main", for: studioID)
        library.authenticated(studioID, name:"Renamed on Mac")
        let duplicate = try library.upsert(second)
        precondition(duplicate == studioID && library.macs.count == 2 && library.selected?.title == "Studio")
        library.selectedID = laptopID
        library = try MacLibrary.decode(JSONEncoder().encode(library), legacyName:"Wrong", legacyDisplay:"wrong")
        precondition(library.selected?.title == "Laptop" && library.selected?.preferredDisplay == "external")
        precondition(library.selected?.pair.key == first.key && library.selected?.pair.url == first.url)
        let moved = Pairing(url: URL(string:"wss://other.example.com/pocketdesk/v1")!, key: second.key)
        let updated = try library.upsert(moved)
        precondition(updated == studioID && library.selected?.preferredDisplay == "main" && library.selected?.pair.url == moved.url)
        do {
            try library.upsert(Pairing(url:first.url, key:second.key))
            preconditionFailure("An address collision must leave both Macs intact")
        } catch MacLibrary.Conflict.addressInUse {}
        let rotated = Pairing(url:URL(string:"wss://DESK.example.com:443/pocketdesk/v1")!, key:Wire.challenge())
        do {
            try library.upsert(rotated, replacing:studioID)
            preconditionFailure("Changing a key requires approval for the matching address")
        } catch MacLibrary.Conflict.keyChanged(let id) { precondition(id == laptopID) }
        precondition(library.selectedID == studioID && library.macs.first?.pair.key == first.key)
        try library.upsert(rotated, replacing:laptopID)
        precondition(library.selectedID == laptopID && library.selected?.pair.key == rotated.key)
        precondition(library.macs.count == 2 && library.selected?.preferredDisplay == "external")
        library.forget(laptopID)
        precondition(library.selectedID == studioID && library.selected?.title == "Studio")
        library.rename(studioID, to:"")
        precondition(library.selected?.title == "Renamed on Mac")
        library.forget(studioID)
        precondition(library.selectedID == nil && library.macs.isEmpty)
        precondition((try? MacLibrary.decode(Data("{}".utf8), legacyName:nil, legacyDisplay:nil)) == nil)
        precondition((try? library.upsert(Pairing(url:URL(string:"ws://example.invalid")!,key:Wire.challenge()))) == nil)
        print("PASS existing Mac migration, separate keys and displays, rename, address changes, collisions and forgetting")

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
