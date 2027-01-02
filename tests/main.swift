import Foundation
var failed = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) { if !ok { failed += 1; print("FAILED line \(line): \(what)") } }
func stops(_ s: String) -> MapLink.Result? { if let u = MapLink.firstURL(in: s), case .route(let r) = MapLink.parse(u) { return r }; return nil }
func near(_ c: Coord?, _ lat: Double, _ lon: Double) -> Bool { c.map { abs($0.lat - lat) < 1e-4 && abs($0.lon - lon) < 1e-4 } ?? false }

// Geo
let muc = Coord(lat: 48.137, lon: 11.575), aug = Coord(lat: 48.371, lon: 10.898)
check(abs(Geo.distance(muc, aug) - 56_500) < 1500, "distance \(Geo.distance(muc, aug))")
check(near(Geo.coord(Geo.world(muc)), muc.lat, muc.lon), "Mercator")
check(Geo.decodePolyline(Geo.encodePolyline([muc, aug])).count == 2 && near(Geo.decodePolyline(Geo.encodePolyline([muc, aug]))[1], aug.lat, aug.lon), "Polyline")
check(Geo.turn(350, 10) == 20 && Geo.turn(10, 350) == -20, "rotation")
check(near(Geo.decodePolyline("_p~iF~ps|U_ulLnnqC_mqNvxq`@", precision: 1e5)[2], 43.252, -126.453), "polyline Google")

let ride = (0...100).map { Geo.move(muc, meters: Double($0) * 500, bearing: 70) }, safe = Geo.discreet([ride, ride.reversed()])
check(safe.count == 2 && safe.allSatisfy { l in l.allSatisfy { Geo.distance($0, muc) > 1000 && Geo.distance($0, ride[100]) > 1000 } }, "start and end hidden")
check(safe.first.map { $0.count > 85 } == true && Geo.discreet([[muc, Geo.move(muc, meters: 400, bearing: 0)]]).isEmpty, "the rest stays")

// Flowing curves
let circle = (0...12).map { CGPoint(x: 100 * cos(Double($0) * .pi / 6), y: 100 * sin(Double($0) * .pi / 6)) }
func off(_ p: [CGPoint], closed: Bool = false, _ d: (CGPoint) -> Double) -> Double {
    zip(p.indices, Smooth.bends(p, closed: closed)).flatMap { i, b in b.map { b in (0...10).map { d(Smooth.at(Double($0) / 10, p[i], b, p[i + 1]).point) } } ?? [] }.max() ?? 0
}
check(Smooth.bends(circle, closed: true).allSatisfy { $0 != nil } && off(circle, closed: true) { q in let r: Double = hypot(Double(q.x), Double(q.y)); return abs(r - 100) } < 0.05, "circle stays round")
let angle90 = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 100)]
check(Smooth.bends(angle90).allSatisfy { $0 == nil }, "corner stays a corner")
let entry = [CGPoint(x: -500, y: 0), CGPoint(x: 0, y: 0), CGPoint(x: 20, y: 3), CGPoint(x: 38, y: 12), CGPoint(x: 52, y: 26)]
check(off(entry) { q in q.x < 0 ? abs(Double(q.y)) : 0 } < 0.3, "straight before a bend stays straight")
check(Smooth.bends([]).isEmpty && Smooth.bends([.zero, .zero, .zero]).count == 2, "empty lines")
// The same bend cut for two neighbouring tiles: straight across the edge (x = 100) and no kink on either side.
let arch = (0...9).map { CGPoint(x: 15 + 20 * Double($0), y: 0.01 * pow(20 * Double($0) - 90, 2)) }
let leftTile = Smooth.bends(Array(arch.prefix(6)) + [CGPoint(x: 122, y: 2)], tile: 100), rightTile = Smooth.bends(arch.map { CGPoint(x: $0.x - 100, y: $0.y) }, tile: 4096)
check(leftTile[4] == nil && rightTile[4] == nil && leftTile[3] != nil && rightTile[5] != nil, "no step at the tile edge")
if let b = leftTile[3] { check(abs(atan2(Double(arch[4].y - b.b.y), Double(arch[4].x - b.b.x)) - atan2(Double(arch[5].y - arch[4].y), 20)) < 0.001, "no kink at the tile edge") }

// Shared storage after AltStore or Sideloadly have signed the app again
let signed = Data([0x30, 0x82, 0xff, 0x00]) + Data("""
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>Name</key><string>x</string><key>Entitlements</key><dict><key>com.apple.security.application-groups</key><array><string>group.other</string><string>group.net.cfdash.app.TEAM</string></array></dict></dict></plist>
""".utf8) + Data([0xff, 0x00])
check(Group.groups(inProfile: signed) == ["group.other", "group.net.cfdash.app.TEAM"], "groups of the profile")
check(Group.groups(inProfile: Data([1, 2, 3])).isEmpty && Group.groups(inProfile: Data("<?xml".utf8)).isEmpty, "broken profile")
check(Group.pick(["group.a", "group.net.cfdash.app.TEAM", "group.a"], own: "group.net.cfdash.app") == ["group.net.cfdash.app.TEAM", "group.a"], "own group first")

// Links
var r = stops("My route https://www.google.com/maps/dir/48.1,11.5/Augsburg/Ulm,+Deutschland/@48.3,10.7,9z/data=!3m1!4b1!4m14!4m13!1m1!4e1!1m5!1m1!1s0x479e:0x1!2m2!1d10.898!2d48.371!1m5!1m1!1s0x2:0x3!2m2!1d9.9934!2d48.4011!3e0?entry=ttu")
check(r?.stops.count == 2 && near(r?.stops[0].coord, 48.371, 10.898) && near(r?.stops[1].coord, 48.4011, 9.9934) && r?.stops[1].name == "Ulm, Deutschland", "Google dir \(String(describing: r))")
r = stops("https://www.google.com/maps/dir//Feldkirch/data=!4m8!4m7!1m0!1m5!1m1!1s0x4:0x5!2m2!1d9.6!2d47.24!3e0")
check(r?.stops.count == 1 && near(r?.stops[0].coord, 47.24, 9.6), "Google empty start \(String(describing: r))")
r = stops("https://www.google.de/maps/dir/Z%C3%BCrich/Salzburg/data=!4m18!4m17!1m10!1m1!1s0x1:0x2!2m2!1d8.5417!2d47.3769!3m4!1m2!1d11.9!2d47.4!3s0x3:0x4!1m5!1m1!1s0x5:0x6!2m2!1d13.0550!2d47.8095")
check(r?.stops.count == 2 && r?.stops[0].via == true && near(r?.stops[0].coord, 47.4, 11.9) && near(r?.stops[1].coord, 47.8095, 13.0550), "Google dragged \(String(describing: r))")
r = stops("https://maps.google.com/maps?saddr=My+Location&daddr=Bregenz&dirflg=dh")
check(r?.stops == [Stop(name: "Bregenz", coord: nil)] && r?.avoidHighways == true, "daddr")
func le(_ v: Double) -> [UInt8] { let u = UInt32(bitPattern: Int32((v * 1e6).rounded())); return [UInt8(u & 255), UInt8(u >> 8 & 255), UInt8(u >> 16 & 255), UInt8(u >> 24)] }
let code = Data([0x15] + le(47.5031) + [0x1d] + le(9.7471) + [0x29, 1, 2]).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
r = stops("https://maps.google.com/?geocode=;\(code)&daddr=Bregenz&saddr=")
check(near(r?.stops.first?.coord, 47.5031, 9.7471), "geocode \(String(describing: r))")
r = stops("https://consent.google.com/m?continue=https%3A%2F%2Fwww.google.com%2Fmaps%2Fplace%2FAchensee%2F%4047.4%2C11.7%2C12z%2Fdata%3D!3d47.4400!4d11.7100&gl=DE")
check(near(r?.stops.first?.coord, 47.4400, 11.7100) && r?.stops.first?.name == "Achensee", "Consent \(String(describing: r))")
r = stops("https://www.google.com/maps/dir/?api=1&destination=48.5,10.5&waypoints=48.2,10.1%7CUlm&travelmode=driving&avoid=tolls")
check(r?.stops.count == 3 && near(r?.stops[0].coord, 48.2, 10.1) && r?.avoidTolls == true, "api=1 \(String(describing: r))")
r = stops("https://maps.apple.com/directions?source=48.1,11.5&destination=49.0,12.1&waypoint=48.7,11.6&waypoint=Kufstein&mode=driving&avoid=highways")
check(r?.stops.count == 3 && near(r?.stops[2].coord, 49, 12.1) && r?.stops[1].name == "Kufstein" && r?.avoidHighways == true, "Apple")
r = stops("https://maps.apple.com/place?coordinate=48.7,11.6&name=K%C3%BChtai")
check(r?.stops == [Stop(name: "Kühtai", coord: Coord(lat: 48.7, lon: 11.6))], "Apple place")
check(near(stops("geo:48.1,11.5?q=48.2,11.6(Treff)")?.stops.first?.coord, 48.1, 11.5), "geo")
check(near(stops("https://waze.com/ul?ll=48.1%2C11.5&navigate=yes")?.stops.first?.coord, 48.1, 11.5), "Waze")
check(MapLink.parse(URL(string: "https://maps.app.goo.gl/AbC?g_st=ic")!) == .short(URL(string: "https://maps.app.goo.gl/AbC?g_st=ic")!), "short link")
check(MapLink.parse(URL(string: "https://example.com/dir/x")!) == .none, "foreign")

// Tracking
var shape = [Coord(lat: 49, lon: 11)]
for _ in 0..<20 { shape.append(Geo.move(shape.last!, meters: 50, bearing: 0)) }
for _ in 0..<20 { shape.append(Geo.move(shape.last!, meters: 50, bearing: 90)) }
func man(_ t: Turn, _ i: Int) -> Maneuver { Maneuver(turn: t, index: i, street: "", toward: "", exit: nil, text: "", spoken: "", lanes: [], angle: 0) }
let route = Route(shape: shape, maneuvers: [man(.start, 0), man(.right, 20), man(.destination, 40)], length: 2000, duration: 200, name: "", limits: [UInt8](repeating: 50, count: 41))
var t = RouteTracker(route)
var pos = Geo.move(shape[0], meters: 300, bearing: 0)
t.update(Geo.move(pos, meters: 8, bearing: 90), accuracy: 5, speed: 14, heading: 0)
check(abs(t.done - 300) < 3 && t.next?.maneuver.turn == .right && abs(t.next!.distance - 700) < 5, "progress \(t.done)")
check(abs(t.point(at: 1025).heading - 90) < 1, "bearing after turn")
let wave = (0...40).map { Geo.move(Geo.move(muc, meters: Double($0) * 20, bearing: 0), meters: 60 * sin(Double($0) / 4), bearing: 90) }
let flow = RouteTracker(Route(shape: wave, maneuvers: [], length: 900, duration: 60, name: "")), goal = flow.along.last!
let steps = stride(from: 0, to: goal - 2, by: 2).map { (flow.point(at: $0), flow.point(at: $0 + 2)) }
check(steps.allSatisfy { abs(Geo.turn($0.heading, $1.heading)) < 8 && Geo.distance($0.coord, $1.coord) < 3 }, "rider flows along the curve")
check(flow.stretch(0, goal).count > 200 && near(Geo.coord(flow.stretch(100, 300)[0]), flow.point(at: 100).coord.lat, flow.point(at: 100).coord.lon), "route drawn as curve")
for _ in 0..<4 { pos = Geo.move(pos, meters: 60, bearing: 270); t.update(pos, accuracy: 5, speed: 14, heading: 270) }
check(t.offRoute, "deviation")
t.update(shape[30], accuracy: 5, speed: 14, heading: 90)
check(!t.offRoute && abs(t.done - 1500) < 5 && t.next?.maneuver.turn == .destination && t.limit == 50, "back on route \(t.done)")
check(route.curviness < 100, "curves")

// Valhalla
let enc = Geo.encodePolyline(shape)
let json = """
{"trip":{"legs":[{"shape":\(String(data: try! JSONEncoder().encode(enc), encoding: .utf8)!),"summary":{"time":200.0},"maneuvers":[
{"type":1,"begin_shape_index":0,"end_shape_index":10,"length":0.5,"instruction":"Los","street_names":["A"]},
{"type":26,"begin_shape_index":10,"end_shape_index":12,"roundabout_exit_count":2,"instruction":"Kreisel","lanes":[{"directions":2,"active":2},{"directions":64}]},
{"type":27,"begin_shape_index":12,"end_shape_index":40,"length":1.4,"instruction":"Raus","street_names":["B 2"]},
{"type":4,"begin_shape_index":40,"end_shape_index":40,"instruction":"Ziel"}]}]}}
"""
let vr = Valhalla.parse(Data(json.utf8))
check(vr.count == 1 && vr[0].maneuvers.count == 3 && vr[0].maneuvers[1].exit == 2 && vr[0].maneuvers[1].street == "B 2" && vr[0].maneuvers[1].lanes.first?.use == true && vr[0].name == "B 2", "Valhalla \(vr)")
var lim = [UInt8](repeating: 0, count: shape.count)
let tr = "{\"shape\":\(String(data: try! JSONEncoder().encode(enc), encoding: .utf8)!),\"edges\":[{\"begin_shape_index\":0,\"end_shape_index\":20,\"speed_limit\":100},{\"begin_shape_index\":20,\"end_shape_index\":40,\"speed_limit\":\"unlimited\"}]}"
Valhalla.applyLimits(Data(tr.utf8), to: &lim, shape: shape, range: 0..<41)
check(lim[5] == 100 && lim[30] == 255, "limits \(lim)")

// Vector tile by hand: layer "water" with a square
func f(_ n: Int, _ b: [UInt8]) -> [UInt8] { [UInt8(n << 3 | 2), UInt8(b.count)] + b }
let geom: [UInt8] = [9, 0, 0, 26, 20, 0, 0, 20, 19, 0, 15]
let feat = f(2, [0, 0]) + [0x18, 3] + f(4, geom)
let layer = f(1, Array("water".utf8)) + f(2, feat) + f(3, Array("class".utf8)) + f(4, f(1, Array("lake".utf8))) + [0x28, 0x80, 0x20]
let tile = VectorTile(Data(f(3, layer)), wanted: ["water"])
let w = tile.layers["water"]?.features.first
check(w?.type == 3 && w?.props["class"]?.string == "lake" && w?.parts.first?.count == 5 && w?.parts[0][2] == .init(x: 10, y: 10), "tile \(String(describing: w))")
check(VectorTile(Data(f(3, layer).dropLast(6)), wanted: ["water"]).layers.count <= 1, "broken tile")
for i in 0..<2000 { var g = SystemRandomNumberGenerator(); _ = VectorTile(Data((0..<(i % 90)).map { _ in UInt8.random(in: 0...255, using: &g) }), wanted: ["water"]) }

// Sun: Munich 27 Dec 2026, sunrise 8:03, sunset 16:26 (CET)
let iso = ISO8601DateFormatter()
check(!Sun.isUp(muc, iso.date(from: "2026-12-27T06:50:00Z")!) && Sun.isUp(muc, iso.date(from: "2026-12-27T07:15:00Z")!), "sunrise")
check(Sun.isUp(muc, iso.date(from: "2026-12-27T15:15:00Z")!) && !Sun.isUp(muc, iso.date(from: "2026-12-27T15:40:00Z")!), "sunset")
var trip = Trip(), meter = LeanMeter()
for i in 0..<20 { meter.gps(speed: 20, turnRate: 20, dt: 1, at: Double(i)); trip.add(meters: 20, seconds: 1, speed: 20, lean: meter.takePeaks(), altitude: 400) }
check(abs(meter.value - 35.4) < 1 && abs(trip.leanRight - 35.4) < 1 && trip.leanLeft == 0 && trip.meters == 400, "lean GPS \(meter.value)")
for i in 0..<30 { meter.motion(rate: -20, dt: 0.1, at: 20 + Double(i) / 10) }
check(abs(meter.value + 35.4) < 1 && meter.takePeaks().left > 30, "lean gyroscope \(meter.value)")
for i in 0..<8 { meter.gps(speed: 20, turnRate: 0, dt: 1, at: 23 + Double(i)); meter.motion(rate: 0, dt: 0.5, at: 23 + Double(i)) }
_ = meter.takePeaks()
for i in 0..<20 { meter.motion(rate: 60, dt: 0.1, at: 31 + Double(i) / 10) }
check(meter.takePeaks().right < 20, "turning in the hand does not count as a peak")
meter.gps(speed: 0, turnRate: 0, dt: 1, at: 34); for i in 0..<20 { meter.motion(rate: 90, dt: 0.1, at: 34 + Double(i) / 10) }
check(abs(meter.value) < 1, "standstill \(meter.value)")

// Handlebar buttons
func press(_ steps: [(Float, Float, Double)]) -> (up: Bool, count: Int, volume: Float)? {
    var p = Presses(); for s in steps { p.change(from: s.0, to: s.1, at: s.2) }
    return p.settle(at: (steps.last?.2 ?? 0) + 0.5)
}
check(press([(0.5, 0.56, 0), (0.56, 0.62, 0.3)]).map { $0.up && $0.volume == 0.5 } == true, "twice louder")
check(press([(0.5, 0.44, 0), (0.44, 0.38, 0.3)])?.up == false, "twice quieter")
check(press([(0.5, 0.56, 0)]) == nil && press([(0.5, 0.56, 0), (0.56, 0.5, 0.2)]) == nil, "no double press")
check(press([(0.5, 0.56, 0), (0.56, 0.62, 0.2), (0.62, 0.68, 0.4)]).map { $0.count == 3 && $0.up && $0.volume == 0.5 } == true, "three times louder")
check(press([(0.5, 0.56, 0), (0.56, 0.62, 0.2), (0.62, 0.68, 0.4), (0.68, 0.74, 0.5)]) == nil && press([(0.5, 0.56, 0), (0.56, 0.62, 2)]) == nil, "holding and slow presses")

// Sign of life from the speed camera app
let hb = { (s: Double) in Date(timeIntervalSince1970: s) }
var beat = Heartbeat()
check(beat.due(hb(0)) && beat.status(hb(0)) == .unknown, "heartbeat start")
beat.ask(hb(0))
check(beat.answer(hb(2)) == 2 && beat.status(hb(3)) == .alive && !beat.due(hb(179)) && beat.due(hb(180)), "answer")
beat.ask(hb(180))
check(beat.status(hb(200)) == .alive && beat.status(hb(226)) == .lost && beat.due(hb(240)), "no answer")
beat.ask(hb(240))
check(beat.status(hb(241)) == .lost, "asking does not switch it back on")
beat.answer(hb(242))
check(beat.status(hb(243)) == .alive && beat.status(hb(700)) == .unknown, "back again, later unknown")
beat.ask(hb(700)); beat.pause()
check(beat.status(hb(900)) == .unknown, tr("Pause"))

// Rain
let rainJSON = #"[{"minutely_15":{"time":[900,1800,2700,3600],"precipitation":[0,0,0,0],"temperature_2m":[8.5,8,7,null]}},{"minutely_15":{"time":[900,1800,2700,3600],"precipitation":[1,1,1,0.4],"temperature_2m":[1,1,1,1]}}]"#
let slots = Rain.parse(Data(rainJSON.utf8)), way = [Rain.Stop(coord: muc, after: 0), Rain.Stop(coord: muc, after: 1800)]
check(slots.count == 2 && slots[0][0] == .init(time: 900, mm: 0, temp: 8.5), "weather read")
check(Rain.minutes(way, slots, now: 300) == 25 && Rain.minutes([way[1]], [slots[1]], now: 300) == 0 && Rain.minutes([way[0]], [slots[0]], now: 300) == nil, "rain \(String(describing: Rain.minutes(way, slots, now: 300)))")
check(Rain.url(way).contains("latitude=48.1"), "weather address \(Rain.url(way))")
Units.choice = .metric
check(Units.speed(27.8) == 100 && Units.limit(120) == 120 && Units.speed == "km/h", "metric")
Units.choice = .auto
Country.current = Country("gb")
check(Units.miles && Country.current.leftHand && Units.limit(48) == 30 && Units.limit(97) == 60 && Units.limit(113) == 70, "UK limits")
check(Format.distanceText(150) == "160 yd" && Format.distanceText(1609) == "1.0 mi" && Format.distanceText(10) == "Now", "miles \(Format.distanceText(150)) \(Format.distanceText(1609))")
Country.current = Country("SE")
check(!Units.miles && Country.current.yellowSigns && !Country.current.leftHand, "Sweden")
check(Country("DE").shield("A 7", .motorway) == .blue && Country("DE").shield("B 310", .main) == .yellow && Country("IT").shield("A22", .motorway) == .green, "shields")
check(Country("FR").shield("E 15", .motorway) == .green && Country("FR").shield("A 6", .motorway) == .red && Country("").shield("Essen", .other) == .white, "E roads")
check(tr("After \(3) of \("x")") == "After 3 of x" && Phrase.fill("%2$@ %1$@ 5 %", ["a", "b"]) == "b a 5 %", "placeholders")
check(Format.distanceText(1234) == "1.2 km" && Format.distanceText(847) == "850 m" && Format.duration(5400) == "1 h 30", "format")

// Journey, elevation profile, weather on the way
let leg = Route(shape: [Coord(lat: 47, lon: 10), Coord(lat: 47.1, lon: 10), Coord(lat: 47.3, lon: 10)], maneuvers: [man(.start, 0), man(.straight, 1), man(.left, 1), man(.destination, 2)], length: 33_358, duration: 3000, name: "")
let legAlong = RouteTracker(leg).along, legSteps = Journey.steps(leg, along: legAlong), spots = Journey.spots(leg, along: legAlong, count: 4)
check(legSteps.map(\.turn) == [.start, .left, .destination] && abs(legSteps[1].seconds - 1000) < 1, "steps \(legSteps)")
check(spots.count == 4 && near(spots[1].coord, 47.1, 10) && near(spots[2].coord, 47.2, 10) && near(spots[3].coord, 47.3, 10) && abs(spots[3].seconds - 3000) < 1, "points \(spots)")
let hills = Journey.heights(Data(#"{"elevation":[500.5,700.5,650.5,900.5]}"#.utf8), spots), rise = Journey.climb(hills)
check(hills.count == 4 && rise.up == 450 && rise.down == 50, "height \(rise)")
check(Journey.heights(Data(#"{"error":true}"#.utf8), spots).isEmpty, "height without data")
let hours = #"{"hourly":{"time":[0,3600],"temperature_2m":[1.5,2.5],"precipitation_probability":[10,60],"weather_code":[0,61]}}"#
let skies = Journey.sky(Data("[\(hours),\(hours)]".utf8), [spots[0], spots[3]], start: Date(timeIntervalSince1970: 600))
check(skies.count == 2 && skies[0].temp == 1.5 && skies[1].chance == 60 && skies[1].code == 61, "weather on the way \(skies)")
check(Journey.look(61, night: false).word == tr("Rain") && Journey.look(3, night: false).word == tr("Overcast"), "weather symbols")
check(Journey.place(Coord(lat: 47.1, lon: 10.005), on: leg.shape, along: legAlong, from: 0, reach: 1500).map { abs($0 - legAlong[1]) < 1 } == true, "place on the route")
check(Journey.place(Coord(lat: 47.1, lon: 10.005), on: leg.shape, along: legAlong, from: 20_000, reach: 1500) == nil, "place is already behind us")
// Passport
var tour = Trip(); tour.start = Date(timeIntervalSince1970: 1_780_000_000); tour.meters = 120_000; tour.moving = 7200; tour.leanLeft = 31; tour.climb = 500
var hop = tour; hop.meters = 30_000; hop.moving = 1800; hop.leanLeft = 12
let pass = PassStats([tour, hop])
check(pass.rides == 2 && pass.days == 1 && pass.meters == 150_000 && pass.longest == 120_000 && pass.leanLeft == 31 && abs(pass.average * 3.6 - 60) < 0.1, "passport \(pass)")
let stamps = Stamp.all([tour, hop])
check(stamps.filter(\.done).map(\.title).contains(tr("Day trip")) && stamps.first { $0.title == tr("Summit climber") }?.progress == 0.5 && Stamp.all([]).allSatisfy { !$0.done }, tr("Stamps"))

// Bends: 500 m straight, a right-hand bend with 40 m radius over 90 degrees, 300 m straight, a hairpin to the left with 15 m radius
func arc(_ l: inout [Coord], _ b: inout Double, radius: Double, turn: Double) {
    let n = Int(abs(turn) / 6)
    for _ in 0..<n { b += turn / Double(n); l.append(Geo.move(l.last!, meters: radius * abs(turn) * .pi / 180 / Double(n), bearing: b)) }
}
var bendy = [Coord(lat: 49.9, lon: 11.6)], dir = 20.0
bendy.append(Geo.move(bendy.last!, meters: 500, bearing: dir)); arc(&bendy, &dir, radius: 40, turn: 90)
bendy.append(Geo.move(bendy.last!, meters: 300, bearing: dir)); arc(&bendy, &dir, radius: 15, turn: -180)
bendy.append(Geo.move(bendy.last!, meters: 300, bearing: dir))
let bendList = Bends.find(bendy)
check(bendList.count == 2 && bendList[0].right && !bendList[1].right && abs(bendList[0].angle - 90) < 15 && bendList[0].grade == .sharp && bendList[1].grade == .hairpin, "bends \(bendList)")
check(bendList.first.map { abs($0.start - 500) < 30 && abs($0.radius - 40) < 15 } == true, "place and radius")
check(Bends.find((0..<100).map { Geo.move(muc, meters: Double($0) * 30, bearing: 40) }).isEmpty, "straight road")
if bendList.count == 2 {
    let b = bendList[0]
    check(Bends.ahead(bendList, done: b.start - 100, speed: 25, turns: []).map { $0.bend == b && abs($0.distance - 100) < 1 } == true, "bend ahead")
    check(Bends.ahead(bendList, done: b.start - 100, speed: 9, turns: []) == nil && Bends.ahead(bendList, done: 0, speed: 25, turns: []) == nil && Bends.ahead(bendList, done: b.start - 100, speed: 25, turns: [b.start + 10]) == nil, "slow, far away or a turn of the route")
}
// The same road ridden with a GPS error of up to 3 m
var rng = 7.0
func wobble() -> Double { rng = (rng * 137.31 + 11.7).truncatingRemainder(dividingBy: 6); return rng - 3 }
var gone = Date(timeIntervalSince1970: 1_780_000_000)
let ridden = Bends.even(bendy).enumerated().filter { $0.offset % 2 == 0 }.map { i, c -> RidePoint in
    gone += 1.5
    return RidePoint(c: Geo.move(Geo.move(c, meters: wobble(), bearing: 0), meters: wobble(), bearing: 90), t: gone, v: 13, h: nil, l: (500...580).contains(Double(i) * 10) ? 31 : Double(i) * 10 > 850 && Double(i) * 10 < 930 ? -24 : 1)
}
let report = BendReport(ridden)
check(report.items.count == 2 && report.right.first?.lean == 31 && report.left.first?.lean == 24 && report.best.first?.bend.right == true && BendReport.steps(report.right) == [0, 0, 0, 1], "bend report \(report)")
check(BendReport([]).items.isEmpty && BendReport(Array(ridden.prefix(4))).items.isEmpty, "ride without bends")

// Rating of roads: the same snake-shaped road counts less at a low limit and not at all in a town
var snake = [Coord(lat: 49.9, lon: 11.6)], way2 = 0.0
for k in 0..<12 { arc(&snake, &way2, radius: 80, turn: k % 2 == 0 ? 90 : -90) }
let flat = (0..<100).map { Geo.move(muc, meters: Double($0) * 30, bearing: 40) }
func at(_ v: UInt8) -> Double { Curves.share(snake, pace: [UInt8](repeating: v, count: snake.count)) }
check(Curves.share(snake) > 0.7 && Curves.share(flat) == 0 && Curves.share([]) == 0 && Curves.share([muc]) == 0, "share of bends \(Curves.share(snake))")
check(at(100) == Curves.share(snake) && at(50) < at(70) && at(70) <= at(100) && at(30) == 0 && at(Curves.town) == 0, "legal speed \(at(30)) \(at(50)) \(at(70))")
let there = flat + flat.reversed()
check(Curves.overlap(flat) == 0 && Curves.overlap(snake) < 0.1 && Curves.overlap(there) > 0.35, "roads ridden twice \(Curves.overlap(there))")
check(Curves.rank(snake, length: 100, wanted: 100) == Curves.rank(snake) && Curves.rank(snake, length: 140, wanted: 100) < Curves.rank(snake), "length of a round trip")
let ring = Curves.circle(muc, length: 100_000, heading: 90)
check(ring.count == 3 && Geo.distance(ring[1], Geo.move(muc, meters: 25_465, bearing: 90)) < 300 && ring.reversed() == Curves.circle(muc, length: 100_000, heading: 90, reversed: true), "circle \(ring)")
check(Curves.scale([(1, 200)], wanted: 120) == 0.6 && Curves.scale([(1, 139), (0.86, 95)], wanted: 120) - 0.93 < 1e-9 && Curves.scale([(1, 139), (0.86, 95)], wanted: 120) > 0.92 && Curves.scale([(1, 500)], wanted: 120) == 0.5, "size of a round trip")
let sides = Curves.detours(from: muc, to: aug)
check(sides.count == 8 && sides.allSatisfy { Geo.distance($0, muc) > 10_000 && Geo.distance($0, aug) > 10_000 }, "detours \(sides)")
// East, then 2 km north into a dead end and back, then on to the east
let junction = Geo.move(muc, meters: 3000, bearing: 90), dead = Geo.move(junction, meters: 2000, bearing: 0), far = Geo.move(junction, meters: 3000, bearing: 90)
let trap = [Stop(name: "", coord: muc), Stop(name: "", coord: dead, radius: 2500), Stop(name: "", coord: far)]
let freed = Curves.straightened(trap, on: [muc, junction, dead, junction, far])
check(freed?[1].coord.map { Geo.distance($0, junction) < 60 } == true && freed?[1].radius == 100 && Curves.straightened(trap, on: [muc, junction, far]) == nil, "dead end \(String(describing: freed))")
// The same with a small triangle of roads as the turning point
let tip = [dead, Geo.move(dead, meters: 60, bearing: 30), Geo.move(dead, meters: 60, bearing: 330), dead]
check(Curves.straightened(trap, on: [muc, junction] + tip + [junction, far])?[1].coord.map { Geo.distance($0, junction) < 80 } == true, "dead end with a triangle")
// A turning loop of 900 m through a village
var village = [dead], vilDir = 270.0
arc(&village, &vilDir, radius: 143, turn: 354)
check(Curves.straightened(trap, on: [muc, junction] + village + [dead, junction, far])?[1].coord.map { Geo.distance($0, junction) < 80 } == true, "dead end with a loop")
// Hairpins with 300 m in between
var alpine = [muc], alpDir = 0.0
for k in 0..<8 { alpine.append(Geo.move(alpine.last!, meters: 300, bearing: alpDir)); arc(&alpine, &alpDir, radius: 12, turn: k % 2 == 0 ? 170 : -170) }
check(Curves.straightened([Stop(name: "", coord: muc), Stop(name: "", coord: alpine[alpine.count / 2], radius: 2500)], on: alpine) == nil, "hairpins are no dead end")
check(Curves.straightened([Stop(name: "", coord: muc), Stop(name: "", coord: snake[20], radius: 2500)], on: snake) == nil, "bends are no dead end")
let asked = Valhalla.routeBody(stops: [Stop(name: "", coord: muc), Stop(name: "", coord: aug, radius: 3000), Stop(name: "", coord: muc)], heading: nil, style: .curviest, avoidTolls: false)
check((asked["locations"] as? [[String: Any]])?[1]["search_filter"] != nil && (asked["locations"] as? [[String: Any]])?.map { $0["type"] as? String } == ["break", "through", "break"], "through an area")
var lim2 = [UInt8](repeating: 0, count: shape.count), pace2 = lim2
let roads = "{\"shape\":\(String(data: try! JSONEncoder().encode(enc), encoding: .utf8)!),\"edges\":[{\"begin_shape_index\":0,\"end_shape_index\":20,\"speed_limit\":50,\"density\":9},{\"begin_shape_index\":20,\"end_shape_index\":40,\"speed\":80,\"density\":1}]}"
Valhalla.applyLimits(Data(roads.utf8), to: &lim2, pace: &pace2, shape: shape, range: 0..<41)
check(lim2[5] == 50 && pace2[5] == Curves.town && lim2[30] == 0 && pace2[30] == 80, "town and usual speed \(pace2)")

// Tours
let gpx = "<?xml version=\"1.0\"?><gpx xmlns=\"http://www.topografix.com/GPX/1/1\"><metadata><name>File</name></metadata><wpt lat=\"1\" lon=\"1\"/><trk><name><![CDATA[Alps & more]]></name><trkseg>" + bendy.map { "<trkpt lat=\"\($0.lat)\" lon=\"\($0.lon)\"><ele>5</ele></trkpt>" }.joined() + "</trkseg></trk></gpx>"
let fromFile = GPX.read(Data(gpx.utf8), name: "x")
check(fromFile?.name == "Alps & more" && fromFile?.line.first == bendy.first && fromFile?.line.last == bendy.last && abs((fromFile?.length ?? 0) - 1180) < 40, "GPX track \(fromFile?.length ?? 0)")
check(GPX.read(Data("<gpx><rte><rtept lat=\"48\" lon=\"11\"/><rtept lat=\"48.1\" lon=\"11\"><name>B</name></rtept></rte></gpx>".utf8), name: "Sunday")?.name == "Sunday", "GPX route")
check(GPX.read(Data("<gpx><wpt lat=\"48\" lon=\"11\"/></gpx>".utf8), name: "") == nil && GPX.read(Data("no xml".utf8), name: "") == nil, "GPX without a way")
let whole = Route(shape: shape, maneuvers: route.maneuvers, length: 2000, duration: 200, name: "T", limits: route.limits), rest = whole.from(10), lead = Route(line: [Geo.move(shape[10], meters: 500, bearing: 180), Geo.move(shape[10], meters: 100, bearing: 180)], name: "")
check(rest.shape.count == 31 && abs(rest.length - 1500) < 2 && abs(rest.duration - 150) < 1 && rest.maneuvers.map(\.index) == [10, 30] && rest.limits.count == 31, "rest of a tour")
let joined = lead.then(rest)
check(joined.shape.count == 33 && joined.maneuvers.map(\.turn) == [.start, .right, .destination] && joined.maneuvers[1].index == 12 && joined.limits.count == 33 && abs(joined.length - 2000) < 3, "way to the tour \(joined.length)")
check(whole.nearest(shape[7]).index == 7 && whole.nearest(shape[7], from: 20).index == 20, "closest point")
var lostAt = RouteTracker(route), off = shape[10]
for _ in 0..<5 { off = Geo.move(off, meters: 60, bearing: 270); lostAt.update(off, accuracy: 5, speed: 14, heading: 270) }
check(lostAt.offRoute && lostAt.away.map { abs($0.distance - 300) < 5 && Geo.distance($0.coord, shape[10]) < 10 } == true, "way back \(String(describing: lostAt.away))")
lostAt.update(shape[11], accuracy: 5, speed: 14, heading: 0)
check(!lostAt.offRoute && lostAt.away == nil, "back again")

// Backup of the rides
var t1 = Trip(), t2 = Trip(); t1.start = Date(timeIntervalSinceReferenceDate: 800_000_000.123); t2.start = t1.start + 9000; t1.meters = 5000; t2.meters = 700
let r1 = Ride(trip: t1, end: t1.start + 600, from: "A", to: "B"), r2 = Ride(trip: t2, end: t2.start + 60)
let saved = try! RideBackup(items: [.init(ride: r1, points: ridden), .init(ride: r2, points: ridden)]).data(), loaded = try! RideBackup.read(saved)
check(loaded.items.map(\.ride) == [r1, r2] && loaded.items[0].points == ridden, "backup")
var longer = r2; longer.end += 100
check(loaded.news([]).count == 2 && loaded.news([r1]).map(\.ride) == [r2] && loaded.news([r1, longer]).isEmpty, "only missing rides")
check((try? RideBackup.read(Data(gpx.utf8))) == nil && (try? RideBackup.read(Data())) == nil, "foreign file")

// Signature
let profile = Data([0x30, 0x82, 0xff]) + Data("<key>CreationDate</key><date>2026-12-27T14:51:00Z</date><key>ExpirationDate</key>\n\t<date>2027-01-03T14:51:00Z</date>".utf8) + Data([0xff])
let ends = Signature.expiry(profile)
check(ends == iso.date(from: "2027-01-03T14:51:00Z") && Signature.expiry(Data([1, 2])) == nil, "expiry \(String(describing: ends))")
check(Signature.warns(ends, now: iso.date(from: "2027-01-02T15:00:00Z")!) && !Signature.warns(ends, now: iso.date(from: "2027-01-02T14:00:00Z")!) && !Signature.warns(nil), "one day before")
print(failed == 0 ? "ALL TESTS PASSED" : "\(failed) FAILED"); exit(failed == 0 ? 0 : 1)
