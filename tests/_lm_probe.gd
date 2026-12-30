extends SceneTree
## Prints the terrain under the landmark positions (headless probe).

func _initialize() -> void:
	var l := CityLayout.new()
	l.build_roads()
	print("--- pier line z=-200 (sdf>0 is land)")
	for x in range(780, 1120, 20):
		print("x=%d sdf=%.1f h=%.2f beach=%.2f %s" % [x, l.land_sdf(x, -200.0), l.height_at(x, -200.0), l.beach_factor(x, -200.0), l.district_at(x, -200.0)])
	print("--- pier cross z at x=860 and x=1010")
	for z in range(-260, -140, 20):
		print("z=%d sdf(x=860)=%.1f sdf(x=1010)=%.1f h(x=860)=%.2f h(x=1010)=%.2f" % [z, l.land_sdf(860.0, z), l.land_sdf(1010.0, z), l.height_at(860.0, z), l.height_at(1010.0, z)])
	print("--- lighthouse")
	for d: Vector2 in [Vector2(0, 0), Vector2(20, 0), Vector2(-20, 0), Vector2(0, 20), Vector2(0, -20), Vector2(40, 0), Vector2(-40, 0)]:
		var p := CityLayout.LIGHT_C + d
		print("%s sdf=%.1f h=%.2f" % [p, l.land_sdf(p.x, p.y), l.height_at(p.x, p.y)])
	print("--- port cranes z=292, ship z=327")
	for x: float in [-1262.0, -1168.0, -1000.0, -1215.0]:
		for z: float in [270.0, 292.0, 310.0, 327.0, 345.0]:
			print("(%d,%d) sdf=%.1f h=%.2f %s" % [x, z, l.land_sdf(x, z), l.height_at(x, z), l.district_at(x, z)])
	print("--- port shoreline z scan at x=-1168")
	for z in range(180, 380, 20):
		print("z=%d sdf=%.1f h=%.2f" % [z, l.land_sdf(-1168.0, z), l.height_at(-1168.0, z)])
	print("--- marina docks z=306")
	for x: float in [-420.0, -330.0, -240.0]:
		for z: float in [280.0, 295.0, 306.0, 320.0, 340.0]:
			print("(%d,%d) sdf=%.1f h=%.2f %s" % [x, z, l.land_sdf(x, z), l.height_at(x, z), l.district_at(x, z)])
	print("--- mast and letters")
	for d: Vector2 in [Vector2(0, 0), Vector2(30, 30), Vector2(58, 58), Vector2(58, -58), Vector2(80, 0)]:
		var p: Vector2 = Vector2(-1230.0, -960.0) + d
		print("%s sdf=%.1f h=%.2f %s" % [p, l.land_sdf(p.x, p.y), l.height_at(p.x, p.y), l.district_at(p.x, p.y)])
	print("--- gas station / diner lot", l.blocks[0].keys())
	for p: Vector2 in [Vector2(-560.0, -350.0), Vector2(-590.0, -385.0), Vector2(-586.0, -318.0), Vector2(-680.0, -350.0), Vector2(-440.0, -350.0), Vector2(-560.0, -230.0)]:
		var hit := {}
		for b: Dictionary in l.blocks:
			if Geometry2D.is_point_in_polygon(p, b["poly"]):
				hit = b
				break
		print("%s sdf=%.1f h=%.2f %s block=%s" % [p, l.land_sdf(p.x, p.y), l.height_at(p.x, p.y), l.district_at(p.x, p.y),
			("kind=%s center=%s area=%.0f lot=%s" % [hit["kind"], hit["center"], hit["area"], hit["lot"]] if not hit.is_empty() else "none")])
	print("--- edges near the lot")
	for e in l.graph.edges:
		var mid: Vector2 = l.graph.edge_point(e, e.length * 0.5)
		if mid.distance_to(Vector2(-560.0, -350.0)) < 110.0:
			print("edge %s kind=%d half=%.1f a=%s b=%s len=%.0f" % [e.name, e.kind, e.half, e.a, e.b, e.length])
	quit(0)
