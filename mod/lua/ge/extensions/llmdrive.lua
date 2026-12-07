-- LLM Drive: front ray-fan distance sensor, road-edge info and a one-call drive control,
-- exposed as tools on BeamNG's built-in MCP server (Options > enable MCP, http://127.0.0.1:29292/mcp).
--   llm_sense  -> rays + road + vehicle state as JSON
--   llm_drive  -> set steering/throttle/brake in one call, returns the same JSON
--   llm_config -> ray count / fov / range / height / debug drawing / watchdog

local M = {}

local min, max, abs, floor = math.min, math.max, math.abs, math.floor

local config = {
  rayCount = 9,          -- rays in the fan
  fovDeg = 180,          -- total spread, centred on straight ahead
  range = 100,           -- metres; a ray that hits nothing reports this
  height = 0.5,          -- ray origin height above the bottom of the vehicle's bounding box
  includeTerrain = true, -- rays also hit terrain (hills, banks)
  ignoreGround = true,   -- hits on surfaces the car could drive on (roughly level with it) count as clear
  debugDraw = false,     -- draw the rays in the world
  drawLabels = true,     -- with debugDraw: distance text at the end of each ray
  drawRoad = true,       -- with debugDraw: edges and centre line of the nearest road segment
  lookahead = 10,        -- aim point reported as road.aheadBearingDeg: this many metres along the road ...
  lookaheadTime = 1.2,   -- ... plus this many seconds of travel at the current speed
  -- Driving style, passed to whichever driver is running in every snapshot (settings.*) so it can be
  -- changed from the menu while the car is moving.
  targetSpeedKmh = 120,  -- cruising speed on a straight road
  aggression = 0.45,     -- 0 = cautious, 1 = hardly slows for bends, brakes late, uses full throttle
  steerStrength = 1.0,   -- multiplier on the driver's steering
  roadInfluence = 1.0,   -- how strongly the road's direction pulls the driver (0 = ignores the road)
  racingLine = 1.0,      -- 1 = the aim point may cut across curves freely, 0 = keeps the car near the middle
  watchdogSec = 3,       -- real-time seconds without llm_drive before the watchdog acts (0 = off)
  brakeWhenIdle = true,  -- watchdog brakes and holds the car; false = it just lets go of the controls
}

local SETTINGS_FILE = "/settings/llmdrive.json"
local NUMBER_KEYS = { "rayCount", "fovDeg", "range", "height", "lookahead", "lookaheadTime", "targetSpeedKmh",
  "aggression", "steerStrength", "roadInfluence", "racingLine", "watchdogSec" }
local BOOLEAN_KEYS = { "includeTerrain", "ignoreGround", "debugDraw", "drawLabels", "drawRoad", "brakeWhenIdle" }
local GROUND_NORMAL_DOT = 0.8 -- surface normal within ~37 deg of the car's up vector = ground

-- steering sign sent to the vehicle for "+1 = right"
local STEER_RIGHT_SIGN = 1

local ELECTRICS_INTERVAL = 0.1 -- seconds between electrics polls while the tools are in use
local ACTIVE_WINDOW = 5        -- keep polling electrics this long after the last tool call
local HOLD_SPEED = 0.5         -- m/s forward; below this a brake request becomes parking brake
local holding = false          -- true while a brake request is being sent as parking brake
-- Starting and stopping a driver from inside the game. The game cannot launch programs, so a small
-- companion service (agent/service.py) polls llm_driver, starts the driver the player asked for and
-- reports back; a running driver is told to stop through stopRequested in its next sensor snapshot.
local clock = 0                -- real seconds since the extension loaded
local driverWant = nil         -- driver the player asked for in game ("fly", "llm", ...) or nil
local stopUntil = -1           -- sensor snapshots carry stopRequested until this time
local driverPaused = false     -- the player paused the driver: its commands are ignored and the car is free
-- Extra data a driver attaches to its commands for a HUD app to draw (the fly's "which neurons
-- fired" frames). The mod does not interpret it: it keeps the newest few with a running number.
local vizFrames, vizSeq = {}, 0
local VIZ_KEEP = 12            -- frames kept; at 20 per second, enough for an app polling 5+ times a second
local lastSense = nil          -- the snapshot returned to the driver on its last call
local lastDriveAt = -100       -- when the last llm_drive call arrived
local service = { seenAt = -100, state = "", message = "", drivers = {} } -- last report from the companion service
local SERVICE_ALIVE_S = 4      -- no report for this long = the service is not running
local STOP_WINDOW_S = 6        -- how long a stop request is repeated to the driver

-- Which car is being driven. A driver is bound to the car the player was in when it was started (or
-- when it first called, if started by hand) and keeps that car after the player switches to another.
-- With nothing bound, everything refers to the player's current car.
local boundVid = nil           -- id of the car a driver is bound to
local lastToolAt = -100        -- when a driver last called llm_sense / llm_drive
local BIND_RELEASE_S = 5       -- a driver silent for this long (and not being started) loses its car

local function targetVehicle()
  if boundVid then
    local veh = getObjectByID(boundVid)
    if veh then return veh end
    boundVid = nil -- the car was removed
  end
  return be:getPlayerVehicle(0)
end

local requestedLookahead = nil -- lookahead a driver asked for on its last call (overrides the setting while it drives)
local lastRoadDir = nil        -- direction of travel along the road at the last road lookup
local ROAD_MEMORY_DOT = 0.34   -- keep that direction while the car points within ~70 deg of it
local FAR_LOOKAHEAD = 2.5      -- road.bendFarDeg looks this many lookaheads down the road
-- road.safeSpeedKmh: cornering and braking the car is assumed capable of, in g, at aggression 0 .. 1
local GRAVITY = 9.81
local CORNER_G_MIN, CORNER_G_MAX = 0.45, 0.9
local BRAKE_G_MIN, BRAKE_G_MAX = 0.3, 0.75 -- gentle and early at low aggression, late and hard at high
local BRAKE_REACTION_S = 0.4   -- time before the brakes are fully on
local CURVE_SPACING = 8        -- metres between the points a curve's radius is measured over
local TURN_SAME_BEND = 2.5      -- walking back from a tight point, the bend continues while the radius is under this multiple of it ...
local TURN_RADIUS = 120         -- ... or under this many metres
local TURN_IN_LEAD_S = 0.6      -- braking is finished this long before turn-in
local AIM_RADIUS_FRACTION = 0.6 -- the aim point is never further than this fraction of the tightest corner's radius ...
local CUT_MIN_FRACTION = 0.2    -- ... and with config.racingLine = 0, cuts at most this fraction of the road's half-width ...
local AIM_MIN = 6               -- ... but not nearer than this many metres
local route = nil              -- node ids of the way ahead chosen at the last road lookup
local ROUTE_SLACK = 3          -- metres beyond the road edge the car may stray and still count as on that route
local yawRateDps = 0          -- smoothed yaw rate of the player vehicle, + = turning right
local lastHeading = nil

local control = { steering = 0, throttle = 0, brake = 0, parkingbrake = 0, reverse = false }
local controlActive = false -- true while an llm_drive command is in force (watchdog armed)
local sinceCommand = 0      -- real seconds since the last llm_drive
local stepRemaining = nil   -- sim seconds left in the current step (nil = not stepping)
local stepDone = true
local activeTimer = 0       -- >0 while tools were called recently
local electricsTimer = 0
local electricsCache = nil
local electricsVid = nil

local worldUp = vec3(0, 0, 1)

local function round(x, n)
  local m = 10 ^ (n or 2)
  return floor(x * m + 0.5) / m
end

-- half size of a vehicle's bounding box measured along `dir`
local function halfExtentAlong(bb, hx, hy, hz, dir)
  return abs(vec3(bb:getAxis(0)):dot(dir)) * hx + abs(vec3(bb:getAxis(1)):dot(dir)) * hy + abs(vec3(bb:getAxis(2)):dot(dir)) * hz
end

-- pose of the player vehicle: centre, forward/right/up unit vectors, ray origin
local function vehiclePose(veh)
  local vid = veh:getId()
  local fwd = vec3(veh:getDirectionVector()):normalized()
  local up = vec3(veh:getDirectionVectorUp()):normalized()
  local right = fwd:cross(up):normalized()
  local center = vec3(veh:getSpawnWorldOOBBCenterXYZ())
  local bb = veh:getSpawnWorldOOBB()
  local hx, hy, hz = be:getObjectOOBBHalfExtentsXYZ(vid)
  local halfLen = halfExtentAlong(bb, hx, hy, hz, fwd)
  local halfUp = halfExtentAlong(bb, hx, hy, hz, up)
  local origin = center + fwd * (halfLen + 0.1) + up * (config.height - halfUp)
  return { vid = vid, fwd = fwd, up = up, right = right, center = center, origin = origin,
    speed = vec3(veh:getVelocity()):length() }
end

-- oriented boxes of every other vehicle within reach of the rays
local function otherVehicleBoxes(pose)
  local boxes = {}
  for i = 0, be:getObjectCount() - 1 do
    local veh = be:getObject(i)
    if veh and veh:getId() ~= pose.vid then
      local id = veh:getId()
      local c = vec3(veh:getSpawnWorldOOBBCenterXYZ())
      local hx, hy, hz = be:getObjectOOBBHalfExtentsXYZ(id)
      if c:distance(pose.origin) <= config.range + hx + hy + hz then
        local bb = veh:getSpawnWorldOOBB()
        boxes[#boxes + 1] = { c = c, x = vec3(bb:getAxis(0)) * hx, y = vec3(bb:getAxis(1)) * hy, z = vec3(bb:getAxis(2)) * hz }
      end
    end
  end
  return boxes
end

-- cast the fan; returns { {angle, dist, hit, pt}, ... } left (-) to right (+)
local function castFan(pose)
  local boxes = otherVehicleBoxes(pose)
  local n = max(1, floor(config.rayCount))
  local rays = {}
  for i = 1, n do
    local angle = n == 1 and 0 or (-config.fovDeg / 2 + config.fovDeg * (i - 1) / (n - 1))
    local a = math.rad(angle)
    local dir = (pose.fwd * math.cos(a) + pose.right * math.sin(a)):normalized()
    local dist, hit = config.range, "none"

    local res = castRay(pose.origin, pose.origin + dir * config.range, config.includeTerrain, false)
    if res and res.pt then
      -- a low ray on a flat surface eventually grazes the ground; that is not an obstacle
      local isGround = config.ignoreGround and res.norm and res.norm:dot(pose.up) > GROUND_NORMAL_DOT
      local d = (res.pt - pose.origin):length()
      if d < dist and not isGround then dist, hit = d, "static" end
    end

    for _, b in ipairs(boxes) do
      local minHit, maxHit = intersectsRay_OBB(pose.origin, dir, b.c, b.x, b.y, b.z)
      if minHit == minHit and maxHit == maxHit and maxHit > 0 and minHit < dist then
        dist, hit = max(minHit, 0), "vehicle"
      end
    end

    rays[i] = { angle = round(angle, 1), dist = round(dist, 2), hit = hit, pt = pose.origin + dir * dist }
  end
  return rays
end

-- Follow the road forward from `start` (on the segment fromId -> toId) for `distance` metres. At each
-- node take the straightest way on. Returns the point reached, the road direction there, and the
-- centre-line points passed (for drawing).
-- Which nodes each node connects to, in both directions. The navgraph does not always list a link
-- on both of its ends, and following only one end's list makes the road appear to stop there.
local adjacency, adjacencyFor = nil, nil
local function neighbours(nodes)
  if adjacencyFor ~= nodes then
    adjacency, adjacencyFor = {}, nodes
    for id, node in pairs(nodes) do
      for otherId in pairs(node.links or {}) do
        if nodes[otherId] then
          adjacency[id] = adjacency[id] or {}
          adjacency[otherId] = adjacency[otherId] or {}
          adjacency[id][otherId], adjacency[otherId][id] = true, true
        end
      end
    end
  end
  return adjacency
end

-- The node that follows fromId -> toId on the remembered route, if that step is on it.
local function routeNext(fromId, toId)
  if not route then return nil end
  for i = 2, #route - 1 do
    if route[i] == toId and route[i - 1] == fromId then return route[i + 1] end
  end
end

-- Also returns the ids of the nodes passed, starting with fromId and toId. Where the remembered route
-- already says which way to go at a node it is followed, so a junction is decided once (when it first
-- comes into view) and the aim point does not flicker between branches from one call to the next.
local function lookAhead(nodes, fromId, toId, start, distance)
  local pos, path, ids = start, { start }, { fromId, toId }
  local adj = neighbours(nodes)
  local dir = (vec3(nodes[toId].pos) - start):normalized()
  for _ = 1, 400 do
    local target = vec3(nodes[toId].pos)
    local leg = target - pos
    local legLen = leg:length()
    if legLen > 1e-3 then dir = leg / legLen end
    if legLen >= distance then
      pos = pos + dir * distance
      path[#path + 1] = pos
      return pos, dir, path, ids
    end
    distance = distance - legLen
    pos = target
    path[#path + 1] = pos
    local bestId = routeNext(fromId, toId)
    local onward = adj[toId] or {}
    if not (bestId and nodes[bestId] and onward[bestId]) then
      local bestDot = -0.3 -- never double back
      bestId = nil
      for nextId in pairs(onward) do
        if nextId ~= fromId and nodes[nextId] then
          local d = (vec3(nodes[nextId].pos) - pos):normalized():dot(dir)
          if d > bestDot then bestId, bestDot = nextId, d end
        end
      end
    end
    if not bestId then break end -- dead end
    fromId, toId = toId, bestId
    ids[#ids + 1] = toId
  end
  return pos, dir, path, ids
end

-- The segment of the remembered route the car is on, if it is still on it and still going that way.
local function routeSegment(nodes, pose)
  if not route then return nil end
  for i = 1, #route - 1 do
    local a, b = nodes[route[i]], nodes[route[i + 1]]
    if a and b then
      local p1, p2 = vec3(a.pos), vec3(b.pos)
      local seg = p2 - p1
      local lenSq = seg:squaredLength()
      if lenSq > 0 then
        local t = (pose.center - p1):dot(seg) / lenSq
        if t >= 0 and t <= 1 and seg:dot(pose.fwd) > -0.2 * math.sqrt(lenSq)
          and (pose.center - (p1 + seg * t)):length() <= max(a.radius, b.radius) + ROUTE_SLACK then
          return route[i], route[i + 1]
        end
      end
    end
  end
end

-- Points every `spacing` metres along a polyline.
local function resample(path, spacing)
  local out, carry = { path[1] }, 0
  for i = 2, #path do
    local leg = path[i] - path[i - 1]
    local len = leg:length()
    if len > 1e-3 then
      local dir = leg / len
      local at = spacing - carry
      while at <= len do
        out[#out + 1] = path[i - 1] + dir * at
        at = at + spacing
      end
      carry = (carry + len) % spacing
    end
  end
  return out
end

-- Radius of the circle through three points (huge when they are in line).
local function circleRadius(p1, p2, p3)
  local a, b, c = (p2 - p1):length(), (p3 - p2):length(), (p3 - p1):length()
  local area2 = (p2 - p1):cross(p3 - p1):length() -- twice the triangle's area
  if area2 < 1e-6 then return math.huge end
  return a * b * c / (2 * area2)
end

-- The fastest the car can be going right now and still make every curve on the way ahead: each
-- curve allows sqrt(lateral grip * radius), and a curve further off allows more now because there
-- is room to brake first. Returns that speed (m/s), the curve that sets it (distance, radius, point),
-- the tightest radius within `near` metres, and that curve's turn-in (distance, point).
local function safeSpeed(path, speed, near)
  local grip = GRAVITY * (CORNER_G_MIN + (CORNER_G_MAX - CORNER_G_MIN) * config.aggression)
  local decel = GRAVITY * (BRAKE_G_MIN + (BRAKE_G_MAX - BRAKE_G_MIN) * config.aggression)
  local margin = speed * BRAKE_REACTION_S -- distance covered before the brakes are fully on
  local pts = resample(path, CURVE_SPACING)
  -- radius at each point from its neighbours two steps either side: a longer baseline, so a kink
  -- between two road nodes does not read as a tight bend and make the speed cap jump about
  local radii = {}
  for i = 2, #pts - 1 do
    local span = (i > 2 and i < #pts - 1) and 2 or 1
    radii[i] = circleRadius(pts[i - span], pts[i], pts[i + span])
  end
  local best, bestDist, bestRadius, bestPos, bestTurnIn, bestTurnInPos = math.huge, nil, nil, nil, nil, nil
  local tightest = math.huge -- smallest radius within `near` metres
  for i = 2, #pts - 1 do
    local radius = radii[i]
    local dist = (i - 1) * CURVE_SPACING
    if dist <= near and radius < tightest then tightest = radius end
    if radius < 3000 then
      -- Brake, then turn: the car has to be down to this point's corner speed not when it reaches the
      -- point but where the bend it belongs to begins, a moment before turn-in. Walk back along the
      -- road for as long as it is still curving to find that place.
      local j = i
      local stillBend = max(radius * TURN_SAME_BEND, TURN_RADIUS)
      while j > 2 and radii[j - 1] < stillBend do j = j - 1 end
      local cornerSpeed = math.sqrt(grip * radius)
      local turnIn = max((j - 1) * CURVE_SPACING - cornerSpeed * TURN_IN_LEAD_S, 0)
      local allowed = math.sqrt(grip * radius + 2 * decel * max(turnIn - margin, 0))
      if allowed < best then
        best, bestDist, bestRadius, bestPos, bestTurnIn, bestTurnInPos = allowed, dist, radius, pts[i], turnIn, pts[j]
      end
    end
  end
  return best, bestDist, bestRadius, bestPos, tightest, bestTurnIn, bestTurnInPos
end

-- distances to the road edges, heading relative to the road and where the road goes next, from the AI navgraph
local function roadInfo(pose)
  -- The road that best matches where the car is AND which way it is going (matters at junctions).
  -- "Which way" is the direction of the road it was on a moment ago for as long as the car still
  -- roughly points along it, so a car angled across a junction or mid-turn keeps its road and its
  -- direction of travel instead of flipping to the crossing road or to the opposite direction.
  local nodes = map.getMap() and map.getMap().nodes
  if not nodes then return { available = false } end
  local n1, n2 = routeSegment(nodes, pose) -- still on the route chosen earlier: stay on it
  if not n1 then
    route = nil
    local way = pose.fwd
    if lastRoadDir and lastRoadDir:dot(pose.fwd) > ROAD_MEMORY_DOT then way = lastRoadDir end
    n1, n2 = map.findBestRoad(pose.center, way)
    if not n1 or not nodes[n1] or not nodes[n2] then return { available = false } end
    if (vec3(nodes[n2].pos) - vec3(nodes[n1].pos)):dot(way) < 0 then n1, n2 = n2, n1 end -- n1 -> n2 = the car's way
  end
  local a, b = nodes[n1], nodes[n2]
  local p1, p2 = vec3(a.pos), vec3(b.pos)
  local seg = p2 - p1
  local segLenSq = seg:squaredLength()
  local t = segLenSq > 0 and clamp((pose.center - p1):dot(seg) / segLenSq, 0, 1) or 0
  local proj = p1 + seg * t
  local halfWidth = a.radius + (b.radius - a.radius) * t

  local dir = segLenSq > 0 and seg:normalized() or vec3(pose.fwd)
  lastRoadDir = dir
  local roadRight = dir:cross(worldUp):normalized()
  local offset = (pose.center - proj):dot(roadRight) -- + = car is right of the centre line

  -- a point on the centre line some way ahead: where to aim, and how much the road bends before it
  local lookahead = requestedLookahead or clamp(config.lookahead + config.lookaheadTime * pose.speed, 2, 200)
  -- as far as the car needs to stop from its current speed: every curve it could still have to brake for
  local stopping = pose.speed * pose.speed / (2 * GRAVITY * BRAKE_G_MIN) + pose.speed * BRAKE_REACTION_S
  local _, _, longPath, longIds = lookAhead(nodes, n1, n2, proj, clamp(stopping + 40, 80, 700))
  route = longIds -- remembered: the next call follows it and only extends its far end
  local safe, curveDist, curveRadius, curvePos, tightest, turnInDist, turnInPos =
    safeSpeed(longPath, pose.speed, lookahead + CURVE_SPACING)
  -- Aiming at a point further round a curve cuts across the inside of it, by about distance^2 / (8 *
  -- radius): that is the racing line, and also how the car leaves the road on the inside. "Racing line"
  -- below 1 limits the cut to a fraction of the road's half-width (0 = stay near the middle) and, in a
  -- hairpin, brings the aim point in to a fraction of the corner's radius. At 1 neither applies.
  local aimDistance = lookahead -- racing line 1: the aim point is wherever the lookahead puts it
  if config.racingLine < 0.99 then
    local cutLimit = math.sqrt(8 * tightest * (CUT_MIN_FRACTION + config.racingLine) * halfWidth)
    aimDistance = clamp(min(lookahead, tightest * AIM_RADIUS_FRACTION, cutLimit), min(lookahead, AIM_MIN), lookahead)
  end
  local aheadPos, aheadDir, path = lookAhead(nodes, n1, n2, proj, aimDistance)
  local toAhead = aheadPos - pose.center
  local _, farDir = lookAhead(nodes, n1, n2, proj, lookahead * FAR_LOOKAHEAD)

  local link = (a.links and a.links[n2]) or (b.links and b.links[n1]) or {}
  local out = {
    available = true,
    segment = { p1 = p1, p2 = p2, r1 = a.radius, r2 = b.radius }, -- for drawing; stripped before output
    path = path,                                                  -- for drawing; stripped before output
    aheadBearingDeg = round(math.deg(math.atan2(toAhead:dot(pose.right), toAhead:dot(pose.fwd))), 1), -- + = aim point is to the right
    aheadDist = round(toAhead:length(), 1),
    bendDeg = round(math.deg(math.atan2(aheadDir:dot(roadRight), aheadDir:dot(dir))), 1), -- + = the road curves right
    bendFarDeg = round(math.deg(math.atan2(farDir:dot(roadRight), farDir:dot(dir))), 1),   -- same, 2.5x further on
    leftEdge = round(halfWidth + offset, 2),
    rightEdge = round(halfWidth - offset, 2),
    width = round(halfWidth * 2, 2),
    headingErrorDeg = round(math.deg(math.atan2(pose.fwd:dot(roadRight), pose.fwd:dot(dir))), 1), -- + = car points right of the road
    onRoad = abs(offset) <= halfWidth,
  }
  if link.speedLimit and link.speedLimit < 1000 then out.speedLimitKmh = round(link.speedLimit * 3.6, 0) end
  if curveDist then
    out.safeSpeedKmh = round(safe * 3.6, 1)   -- do not be going faster than this right now
    out.curveAheadM = round(curveDist, 0)     -- the curve that sets it: how far ahead ...
    out.curveRadiusM = round(curveRadius, 0)  -- ... and how tight
    out.turnInM = round(turnInDist, 0)        -- where the braking for it has to be finished (0 = already in the bend)
    out.curvePos, out.turnInPos = curvePos, turnInPos -- for drawing; stripped before output
  end
  return out
end

local function requestElectrics(vid)
  be:queueObjectLua(vid, [[local e=electrics.values obj:queueGameEngineLua(string.format("extensions.llmdrive.onElectrics(%d,%q)", obj:getId(), jsonEncode({rpm=e.rpm,gear=e.gear,wheelspeed=e.wheelspeed,steering=e.steering_input,throttle=e.throttle,brake=e.brake,parkingbrake=e.parkingbrake})))]])
end

local function onElectrics(vid, json)
  local ok, data = pcall(jsonDecode, json)
  if ok and type(data) == "table" then electricsCache, electricsVid = data, vid end
end

local function vehicleInfo(veh, pose)
  local vel = vec3(veh:getVelocity())
  local out = {
    speedKmh = round(vel:length() * 3.6, 1),
    forwardKmh = round(vel:dot(pose.fwd) * 3.6, 1), -- negative when rolling backwards
    lateralKmh = round(vel:dot(pose.right) * 3.6, 1), -- + = sliding to the right
    yawRateDps = round(yawRateDps, 1), -- + = turning right
    damage = veh.getSectionDamageSum and round(veh:getSectionDamageSum() or 0, 0) or nil,
  }
  local e = electricsVid == pose.vid and electricsCache or nil
  if e then
    out.rpm = e.rpm and round(e.rpm, 0)
    out.gear = e.gear
    out.wheelspeedKmh = e.wheelspeed and round(e.wheelspeed * 3.6, 1)
    out.steeringActual = e.steering and round(e.steering * STEER_RIGHT_SIGN, 2)
    out.throttleActual = e.throttle and round(e.throttle, 2)
    out.brakeActual = e.brake and round(e.brake, 2)
  end
  return out
end

-- full sensor snapshot as a table, or nil when there is no player vehicle
local function sense()
  local veh = targetVehicle()
  if not veh then return nil end
  activeTimer = ACTIVE_WINDOW
  local pose = vehiclePose(veh)
  local rays = {}
  for i, r in ipairs(castFan(pose)) do rays[i] = { angle = r.angle, dist = r.dist, hit = r.hit } end
  local road = roadInfo(pose)
  road.segment, road.path, road.curvePos, road.turnInPos = nil, nil, nil, nil
  return {
    rays = rays,
    rayRange = config.range,
    road = road,
    vehicle = vehicleInfo(veh, pose),
    control = control,
    stepDone = stepDone,
    physicsRunning = be:getPhysicsRunning(),
    stopRequested = clock < stopUntil or nil, -- the player pressed Stop in game: the driver should exit
    paused = driverPaused or nil,             -- the player pressed Pause: commands are being ignored
    settings = { targetSpeedKmh = config.targetSpeedKmh, aggression = config.aggression, steerStrength = config.steerStrength,
      roadInfluence = config.roadInfluence },
  }
end

local function senseJson()
  local data = sense()
  if not data then return "no vehicle (load a level and spawn a car)", true end
  lastSense = data
  return jsonEncode(data), false
end

local function saveConfig()
  jsonWriteFile(SETTINGS_FILE, config, true)
end

-- copy known keys of the right type from `values` into config, then clamp
local function applyConfig(values)
  if type(values) ~= "table" then return end
  for _, k in ipairs(NUMBER_KEYS) do
    if tonumber(values[k]) then config[k] = tonumber(values[k]) end
  end
  for _, k in ipairs(BOOLEAN_KEYS) do
    if type(values[k]) == "boolean" then config[k] = values[k] end
  end
  config.rayCount = clamp(floor(config.rayCount), 1, 181)
  config.fovDeg = clamp(config.fovDeg, 0, 360)
  config.range = clamp(config.range, 1, 1000)
  config.height = clamp(config.height, 0, 5)
  config.lookahead = clamp(config.lookahead, 2, 200)
  config.lookaheadTime = clamp(config.lookaheadTime, 0, 5)
  config.targetSpeedKmh = clamp(config.targetSpeedKmh, 5, 400)
  config.aggression = clamp(config.aggression, 0, 1)
  config.roadInfluence = clamp(config.roadInfluence, 0, 5)
  config.racingLine = clamp(config.racingLine, 0, 1)
  config.steerStrength = clamp(config.steerStrength, 0.2, 3)
  config.watchdogSec = max(config.watchdogSec, 0)
end

-- The arcade gearbox has two pedals that swap roles with the direction of travel: the throttle pedal
-- drives forward and brakes a car rolling backwards; the brake pedal brakes a car rolling forwards and
-- drives it backwards once stopped. So "go" and "stop" are mapped onto the pedals by the direction the
-- driver asked for, and below walking pace "stop" is sent as parking brake: the pedal that stops the
-- car would otherwise start it moving the other way.
local function speedInDriveDirection(veh)
  local forward = vec3(veh:getVelocity()):dot(vec3(veh:getDirectionVector()):normalized())
  return control.reverse and -forward or forward
end

local function stopWouldReverseDirection(veh)
  return speedInDriveDirection(veh) < HOLD_SPEED
end

local function applyControl(veh)
  local go, stop, parkingbrake = control.throttle, control.brake, control.parkingbrake
  holding = stop > 0 and stopWouldReverseDirection(veh)
  if holding then stop, parkingbrake = 0, max(parkingbrake, control.brake) end
  local throttlePedal, brakePedal = go, stop
  if control.reverse then throttlePedal, brakePedal = stop, go end
  be:queueObjectLua(veh:getId(), string.format(
    'input.event("steering", %f, 2) input.event("throttle", %f, 2) input.event("brake", %f, 2) input.event("parkingbrake", %f, 2)',
    control.steering * STEER_RIGHT_SIGN, throttlePedal, brakePedal, parkingbrake))
end

-- let go of every input so the player can drive
local function release()
  control.reverse = false
  control.steering, control.throttle, control.brake, control.parkingbrake = 0, 0, 0, 0
  controlActive = false
  local veh = targetVehicle()
  if veh then applyControl(veh) end
end

-- with "brake when idle" off, nothing may stay held once no driver is sending commands
local function releaseIfIdle()
  if not config.brakeWhenIdle and not controlActive then release() end
end

local tools = {}

-- a driver may pass its own lookahead (e.g. longer at speed); it applies until that driver goes quiet
local function noteLookahead(args)
  local value = args and tonumber(args.lookahead)
  if value then requestedLookahead = clamp(value, 2, 200) end
end

-- every driver call: keep its car bound (args.id picks one explicitly, else the player's car at first call)
local function noteDriverCall(args)
  lastToolAt = clock
  local id = args and tonumber(args.id)
  if id then
    boundVid = id
  elseif not boundVid then
    local playerId = be:getPlayerVehicleID(0)
    if playerId and playerId >= 0 then boundVid = playerId end
  end
end

function tools.llm_sense(args)
  noteDriverCall(args)
  noteLookahead(args)
  return senseJson()
end

function tools.llm_drive(args)
  args = args or {}
  noteDriverCall(args)
  if type(args.viz) == "table" then
    vizSeq = vizSeq + 1
    args.viz.seq = vizSeq
    vizFrames[#vizFrames + 1] = args.viz
    if #vizFrames > VIZ_KEEP then table.remove(vizFrames, 1) end
  end
  local veh = targetVehicle()
  if not veh then return "no vehicle (load a level and spawn a car)", true end
  if driverPaused then -- the driver stays loaded and keeps sensing; the car is the player's until resumed
    lastDriveAt = clock
    noteLookahead(args)
    return senseJson()
  end
  control.steering = clamp(tonumber(args.steering) or 0, -1, 1)
  control.throttle = clamp(tonumber(args.throttle) or 0, 0, 1)
  control.brake = clamp(tonumber(args.brake) or 0, 0, 1)
  control.parkingbrake = clamp(tonumber(args.parkingbrake) or 0, 0, 1)
  control.reverse = args.reverse == true
  noteLookahead(args)
  lastDriveAt = clock
  applyControl(veh)
  -- an all-zero command hands the car back; there is nothing left for the watchdog to guard
  controlActive = control.steering ~= 0 or control.throttle ~= 0 or control.brake ~= 0 or control.parkingbrake ~= 0
  sinceCommand = 0

  local duration = tonumber(args.duration)
  if duration and duration > 0 then
    stepRemaining, stepDone = duration, false
    be:setPhysicsRunning(true)
  end
  return senseJson()
end

function tools.llm_config(args)
  if args and next(args) then
    applyConfig(args)
    saveConfig()
    releaseIfIdle()
  end
  return jsonEncode(config), false
end

-- For the companion service: report what it is doing, learn which driver the player wants.
function tools.llm_driver(args)
  args = args or {}
  service.seenAt = clock
  service.state = tostring(args.state or "")
  service.message = tostring(args.message or "")
  if type(args.drivers) == "table" then service.drivers = args.drivers end
  -- the driver ended by itself (finished, crashed): the request is done with
  if args.ended and driverWant == args.ended then driverWant = nil end
  return jsonEncode({ want = driverWant }), false
end

-- The driver gets the car the player is in right now, and keeps it if the player then switches cars.
local function startDriver(name)
  driverWant, stopUntil, driverPaused = tostring(name), -1, false
  local playerId = be:getPlayerVehicleID(0)
  boundVid = (playerId and playerId >= 0) and playerId or nil
end

local function stopDriver()
  driverWant, stopUntil, driverPaused = nil, clock + STOP_WINDOW_S, false
end

-- Pause: the driver keeps running (no reload to resume) but its commands are ignored and every input
-- is let go, so the player can drive the car or leave it where it is. Resume hands it straight back.
local function pauseDriver(on)
  driverPaused = on == true
  if driverPaused then release() end
end

-- for the UI: what is asked for, what the service says, whether something is actually driving
local function driverState()
  local veh = targetVehicle()
  return {
    want = driverWant,
    serviceAlive = clock - service.seenAt < SERVICE_ALIVE_S,
    state = service.state,
    message = service.message,
    drivers = service.drivers,
    driving = clock - lastDriveAt < 1.5,
    paused = driverPaused,
    speedKmh = veh and round(vec3(veh:getVelocity()):length() * 3.6, 0) or 0, -- of the driven car
    vehicle = boundVid and veh and veh.getJBeamFilename and veh:getJBeamFilename() or nil, -- the car a driver is bound to
    playerInIt = boundVid == nil or boundVid == be:getPlayerVehicleID(0),
    debugDraw = config.debugDraw,
    targetSpeedKmh = config.targetSpeedKmh,
    aggression = config.aggression,
    roadInfluence = config.roadInfluence,
  }
end

-- For a HUD app drawing the driver's inner workings: the frames it has not seen yet (those numbered
-- above `since`), plus what the driver last read and sent. Costs no raycasts: it reuses the snapshot
-- the driver was given.
local function vizState(since)
  since = tonumber(since) or 0
  local frames = {}
  for _, frame in ipairs(vizFrames) do
    if frame.seq > since then frames[#frames + 1] = frame end
  end
  local s = lastSense or {}
  return {
    seq = vizSeq,
    frames = frames,
    driving = clock - lastDriveAt < 1.5,
    paused = driverPaused,
    want = driverWant,
    control = control,
    rays = s.rays,
    rayRange = s.rayRange,
    speedKmh = s.vehicle and s.vehicle.speedKmh or 0,
    aheadBearingDeg = s.road and s.road.aheadBearingDeg or nil,
  }
end

local schemas = {
  llm_driver = {
    description = "Used by the LLM Drive companion service (agent/service.py): report its state and get the driver the player asked for in game. Returns {want}.",
    inputSchema = { type = "object", properties = {
      state = { type = "string", description = "idle | starting | running | stopping | error" },
      message = { type = "string", description = "One line shown to the player (e.g. the driver's last log line)" },
      drivers = { type = "object", description = "Available drivers: name -> label" },
      ended = { type = "string", description = "Name of a driver whose process just exited" },
    } },
  },
  llm_sense = {
    inputSchema = { type = "object", properties = {
      lookahead = { type = "number", description = "Metres along the road to the aim point for this driver (default: the saved setting). Lasts until calls stop" },
      id = { type = "integer", description = "Vehicle to sense and drive. Default: the car the player was in when the driver first called; the driver keeps that car if the player switches to another" },
    } },
    description = "LLM Drive sensor snapshot for the player vehicle as JSON. rays: fan from the front bumper, each {angle (deg, - = left, + = right, 0 = straight ahead), dist (m; equals rayRange when nothing was hit), hit ('static' | 'vehicle' | 'none')}. road: leftEdge/rightEdge (m to each road edge, negative = past it), width, headingErrorDeg (+ = car points right of the road direction), aheadBearingDeg (+ = the road's centre line 'lookahead' metres on is to the right: steer that way to follow the road), aheadDist, bendDeg (+ = the road curves right before that point), bendFarDeg (the same 2.5x further on), safeSpeedKmh (the fastest the car can be going right now and still brake in time for every curve ahead: brake if above it), curveAheadM / curveRadiusM (the curve that sets it; the cap is timed so braking is finished by its turn-in, turnInM ahead, and the car goes through the bend at a steady speed), onRoad, speedLimitKmh. vehicle: speedKmh, forwardKmh, lateralKmh, yawRateDps (+ = turning right), damage, rpm, gear. settings: the driving style the player set in the menu (targetSpeedKmh, bendCaution, steerStrength); a driver should follow it. control: last commanded inputs.",
  },
  llm_drive = {
    description = "Set steering, throttle and brake on the player vehicle in one call and return the llm_sense JSON. Omitted inputs are set to 0. Braking only ever stops the car: once it has stopped the brake is held as parking brake. Pass reverse=true to drive backwards. Inputs hold until the next call; if no call arrives within the watchdog time the car is braked. Pass 'duration' to run the simulation for that many seconds and then pause it (step mode): poll llm_sense until stepDone is true.",
    inputSchema = { type = "object", properties = {
      steering = { type = "number", description = "-1 (full left) .. 1 (full right)" },
      throttle = { type = "number", description = "0 .. 1" },
      brake = { type = "number", description = "0 .. 1" },
      parkingbrake = { type = "number", description = "0 .. 1 (default 0)" },
      reverse = { type = "boolean", description = "Drive backwards: throttle then accelerates in reverse and brake stops the car. Arcade gearbox only (default false)" },
      lookahead = { type = "number", description = "Metres along the road to the aim point for this driver (default: the saved setting). Lasts until calls stop" },
      id = { type = "integer", description = "Vehicle to sense and drive. Default: the car the player was in when the driver first called; the driver keeps that car if the player switches to another" },
      viz = { type = "object", description = "Anything the driver wants a HUD app to draw (e.g. the fly's neuron activity). Kept as the newest few frames, readable in the UI through extensions.llmdrive.vizState(since)" },
      duration = { type = "number", description = "Step mode: simulate this many seconds, then pause physics" },
    } },
  },
  llm_config = {
    description = "Get or change LLM Drive settings; returns the current settings as JSON. Call with no arguments to read them.",
    inputSchema = { type = "object", properties = {
      rayCount = { type = "integer", description = "Number of rays in the fan (default 9)" },
      fovDeg = { type = "number", description = "Total spread in degrees, centred straight ahead (default 180)" },
      range = { type = "number", description = "Ray length in metres (default 100)" },
      height = { type = "number", description = "Ray origin height above the bottom of the vehicle (default 0.5)" },
      includeTerrain = { type = "boolean", description = "Rays hit terrain as well as objects (default true)" },
      ignoreGround = { type = "boolean", description = "Treat hits on drivable ground (surface roughly level with the car) as clear (default true)" },
      debugDraw = { type = "boolean", description = "Draw the rays in the game world" },
      drawLabels = { type = "boolean", description = "With debugDraw: show the distance at the end of each ray (default true)" },
      drawRoad = { type = "boolean", description = "With debugDraw: show the edges and centre line of the nearest road segment (default true)" },
      lookahead = { type = "number", description = "Aim point behind road.aheadBearingDeg: metres along the road (default 10) ..." },
      lookaheadTime = { type = "number", description = "... plus this many seconds of travel at the current speed (default 1.2)" },
      targetSpeedKmh = { type = "number", description = "Driving style passed to drivers as settings.targetSpeedKmh (default 60)" },
      aggression = { type = "number", description = "settings.aggression: 0 cautious .. 1 hardly slows for bends, brakes late, full throttle (default 0.3)" },
      steerStrength = { type = "number", description = "settings.steerStrength: multiplier on the driver's steering (default 1)" },
      racingLine = { type = "number", description = "How freely the aim point may cut across curves: 1 = no limit (default), 0 = keeps the car near the middle of the road" },
      roadInfluence = { type = "number", description = "settings.roadInfluence: how strongly the road's direction pulls the driver, 0 = ignores the road (default 1)" },
      watchdogSec = { type = "number", description = "Seconds without llm_drive before the watchdog acts; 0 disables (default 3)" },
      brakeWhenIdle = { type = "boolean", description = "Watchdog brakes and holds the car (default true); false = it only releases the controls so the player can drive" },
    } },
  },
}

-- The MCP server lists every function on the mcp_tools extension, so adding ours there exposes them.
local function registerTools()
  local t = rawget(_G, 'mcp_tools')
  if type(t) ~= "table" or t.llm_sense == tools.llm_sense then return end
  t.schemas = t.schemas or {}
  for name, fn in pairs(tools) do
    t[name] = fn
    t.schemas[name] = schemas[name]
  end
  log('I', 'llmdrive', 'registered MCP tools: llm_sense, llm_drive, llm_config, llm_driver')
end

local function unregisterTools()
  local t = rawget(_G, 'mcp_tools')
  if type(t) ~= "table" then return end
  for name, fn in pairs(tools) do
    if t[name] == fn then
      t[name] = nil
      if t.schemas then t.schemas[name] = nil end
    end
  end
end

-- The driver has gone: leave its car stopped (or free, per the setting) and go back to the player's car.
local function unbind()
  local veh = getObjectByID(boundVid)
  if veh and (controlActive or control.brake > 0 or control.parkingbrake > 0) then
    local hold = config.brakeWhenIdle and 1 or 0
    be:queueObjectLua(veh:getId(), string.format(
      'input.event("steering", 0, 2) input.event("throttle", 0, 2) input.event("brake", 0, 2) input.event("parkingbrake", %d, 2)', hold))
  end
  -- nothing of the old driver's state may leak onto the car the player is in
  control.steering, control.throttle, control.brake, control.parkingbrake, control.reverse = 0, 0, 0, 0, false
  controlActive, holding, boundVid, driverPaused = false, false, nil, false
  lastHeading, yawRateDps, lastRoadDir, route, electricsCache = nil, 0, nil, nil, nil
end

local function onUpdate(dtReal, dtSim)
  clock = clock + dtReal
  registerTools()
  if boundVid and not driverWant and clock - lastToolAt > BIND_RELEASE_S then unbind() end

  if stepRemaining then
    stepRemaining = stepRemaining - (dtSim or 0)
    if stepRemaining <= 0 then
      be:setPhysicsRunning(false)
      stepRemaining, stepDone = nil, true
    end
  end

  -- watchdog: a driver that stops sending commands must not leave the car under power
  if controlActive and not stepRemaining and be:getPhysicsRunning() then
    sinceCommand = sinceCommand + dtReal
    if config.watchdogSec > 0 and sinceCommand > config.watchdogSec then
      if config.brakeWhenIdle then
        controlActive = false
        -- keep control.reverse as it is so the stop is applied against the current direction of travel
        control.steering, control.throttle, control.brake = 0, 0, 1
        local veh = targetVehicle()
        if veh then applyControl(veh) end
      else
        release()
      end
      log('W', 'llmdrive', 'no llm_drive command for ' .. config.watchdogSec .. 's: ' .. (config.brakeWhenIdle and 'braking' or 'releasing the controls'))
    end
  end

  -- swap brake <-> parking brake as the car crosses the hold speed
  if control.brake > 0 then
    local veh = targetVehicle()
    if veh and stopWouldReverseDirection(veh) ~= holding then applyControl(veh) end
  end

  if activeTimer > 0 and dtSim and dtSim > 0 then
    local veh = targetVehicle()
    if veh then
      local fwd = veh:getDirectionVector()
      local heading = math.atan2(fwd.x, fwd.y) -- clockwise from +y, so it grows when turning right
      if lastHeading then
        local delta = (heading - lastHeading + math.pi) % (2 * math.pi) - math.pi
        yawRateDps = yawRateDps + 0.3 * (math.deg(delta) / dtSim - yawRateDps)
      end
      lastHeading = heading
    end
  elseif activeTimer <= 0 then
    lastHeading, yawRateDps = nil, 0
    requestedLookahead = nil
    if not config.debugDraw then lastRoadDir, route = nil, nil end -- nobody is looking: forget the way ahead
  end

  if activeTimer > 0 then
    activeTimer = activeTimer - dtReal
    electricsTimer = electricsTimer + dtReal
    if electricsTimer >= ELECTRICS_INTERVAL then
      electricsTimer = 0
      local veh = targetVehicle()
      if veh then requestElectrics(veh:getId()) end
    end
  end
end

local colClear, colStatic, colVehicle = ColorF(0.2, 1, 0.3, 0.9), ColorF(1, 0.15, 0.1, 0.9), ColorF(1, 0.6, 0, 0.9)
local colEdge, colCentre, colOrigin = ColorF(0.1, 0.7, 1, 0.9), ColorF(1, 1, 1, 0.5), ColorF(1, 1, 1, 1)
local colText, colTextBg = ColorF(1, 1, 1, 1), ColorI(0, 0, 0, 180)
local colAhead = ColorF(1, 0.9, 0.1, 0.9)
local RAY_RADIUS = 0.02

local function drawRoad(pose)
  local road = roadInfo(pose)
  local seg = road.segment
  if not seg then return end
  -- the way ahead and the aim point at its end
  local lift = worldUp * 0.35
  for i = 2, #road.path do
    debugDrawer:drawCylinder(road.path[i - 1] + lift, road.path[i] + lift, 0.05, colAhead)
  end
  debugDrawer:drawSphere(road.path[#road.path] + lift, 0.35, colAhead)
  -- the curve that currently limits the speed, when it is actually holding the car back
  if road.curvePos and road.safeSpeedKmh < config.targetSpeedKmh then
    -- orange post: turn-in, where the braking has to be done; red: the tight point that sets the speed
    debugDrawer:drawCylinder(road.turnInPos, road.turnInPos + worldUp * 2.5, 0.12, colVehicle)
    debugDrawer:drawSphere(road.curvePos + lift, 0.6, colStatic)
    debugDrawer:drawTextAdvanced(road.curvePos + worldUp * 1.6,
      String(string.format("R %d m: %d km/h now", road.curveRadiusM, road.safeSpeedKmh)), colText, true, false, colTextBg)
  end
  local along = seg.p2 - seg.p1
  if along:squaredLength() == 0 then return end
  local side = along:normalized():cross(worldUp):normalized()
  local lift = worldUp * 0.3
  local a, b = seg.p1 + lift, seg.p2 + lift
  debugDrawer:drawCylinder(a - side * seg.r1, b - side * seg.r2, 0.03, colEdge)
  debugDrawer:drawCylinder(a + side * seg.r1, b + side * seg.r2, 0.03, colEdge)
  debugDrawer:drawLine(a, b, colCentre)
end

local function onPreRender()
  if not config.debugDraw then return end
  local veh = targetVehicle()
  if not veh then return end
  local pose = vehiclePose(veh)
  debugDrawer:drawSphere(pose.origin, 0.08, colOrigin)
  for _, r in ipairs(castFan(pose)) do
    local col = r.hit == "static" and colStatic or r.hit == "vehicle" and colVehicle or colClear
    debugDrawer:drawCylinder(pose.origin, r.pt, RAY_RADIUS, col)
    if r.hit ~= "none" then
      debugDrawer:drawSphere(r.pt, 0.2, col)
      if config.drawLabels then
        debugDrawer:drawTextAdvanced(r.pt + worldUp * 0.4, String(string.format("%.1f m", r.dist)), colText, true, false, colTextBg)
      end
    end
  end
  if config.drawRoad then drawRoad(pose) end
end

-- for the settings page: current settings plus a live sensor snapshot
local function getState()
  return { config = config, sense = sense() }
end

local function setConfig(values)
  applyConfig(values)
  saveConfig()
  releaseIfIdle()
  return config
end

local function onExtensionLoaded()
  applyConfig(jsonReadFile(SETTINGS_FILE))
  registerTools()
  log('I', 'llmdrive', 'LLM Drive loaded')
end

local function onExtensionUnloaded()
  unregisterTools()
end

M.getState = getState
M.setConfig = setConfig
M.startDriver = startDriver
M.stopDriver = stopDriver
M.pauseDriver = pauseDriver
M.vizState = vizState
M.driverState = driverState
M.onUpdate = onUpdate
M.onPreRender = onPreRender
M.onExtensionLoaded = onExtensionLoaded
M.onExtensionUnloaded = onExtensionUnloaded
M.onElectrics = onElectrics

-- also callable from the in-game console: llmdrive.sense(), llmdrive.drive{...}, llmdrive.config{...}
M.sense = tools.llm_sense
M.drive = tools.llm_drive
M.config = tools.llm_config

return M
