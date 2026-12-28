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
func press(_ steps: [(Float, Float, Double)]) -> (up: Bool, volume: Float)? {
    var p = Presses(); for s in steps { p.change(from: s.0, to: s.1, at: s.2) }
    return p.settle(at: (steps.last?.2 ?? 0) + 0.5)
}
check(press([(0.5, 0.56, 0), (0.56, 0.62, 0.3)]).map { $0.up && $0.volume == 0.5 } == true, "twice louder")
check(press([(0.5, 0.44, 0), (0.44, 0.38, 0.3)])?.up == false, "twice quieter")
check(press([(0.5, 0.56, 0)]) == nil && press([(0.5, 0.56, 0), (0.56, 0.5, 0.2)]) == nil, "no double press")
check(press([(0.5, 0.56, 0), (0.56, 0.62, 0.2), (0.62, 0.68, 0.4)]) == nil && press([(0.5, 0.56, 0), (0.56, 0.62, 2)]) == nil, "holding and slow presses")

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
print(failed == 0 ? "ALL TESTS PASSED" : "\(failed) FAILED"); exit(failed == 0 ? 0 : 1)
