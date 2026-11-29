-- Executes the exact shipped native-client controller; game APIs are port fixtures.
-- Replaces obsolete tests that asserted the removed token/PayCut shortcut.
local passed, failed = 0, 0
local function eq(actual, expected, message)
	assert(actual == expected, (message or "Unexpected value") .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
end
local function test(name, callback)
	local ok, err = pcall(callback)
	if ok then passed = passed + 1; print("PASS core | " .. name)
	else failed = failed + 1; print("FAIL core | " .. name .. " | " .. tostring(err)) end
end
local function fixture(config)
	local f = { time = 0, calls = {}, jobs = {}, available = true, autoActivate = true, autoPost = true, hang = {}, errors = {}, values = {}, on = {} }
	f.state = { alive = true, character = {}, active = false, videoOpen = false, videoReady = false, videoPosted = false, cuts = 0 }
	local function action(kind)
		table.insert(f.calls, { kind = kind, at = f.time, cut = f.controller and f.controller.session and f.controller.session.id })
		if f.on[kind] then f.on[kind]() end
		local job = { done = not f.hang[kind], ok = not f.errors[kind], error = f.errors[kind], value = f.values[kind], at = f.time }
		if job.done then job.completedAt = f.time end
		job.cancel = function() job.cancelled = true end
		table.insert(f.jobs, job)
		if kind == "NEXT" and f.autoActivate then
			f.state.active, f.state.videoOpen, f.state.videoPosted = true, false, false
		elseif kind == "POST" and f.autoPost then f.state.videoPosted = true end
		return job
	end
	f.controller = newAutoCutController({
		now = function() return f.time end,
		snapshot = function() if f.on.read then f.on.read() end; return table.clone(f.state) end,
		discover = function() if not f.available then return nil, "missing module" end; return action("INIT") end,
		next = function()
			if f.noNext then return nil, "No safe Next/Call" end
			return action("NEXT")
		end,
		solve = function() return action("SOLVE") end,
		finish = function() return action("DONE") end,
		post = function() return action("POST") end
	}, config)
	function f.tick(dt) f.time = f.time + (dt or 0.01); f.controller:step() end
	function f.count(kind)
		local n = 0; for _, call in ipairs(f.calls) do if call.kind == kind then n = n + 1 end end; return n
	end
	function f.solve()
		f.state.active = true; f.controller:setEnabled(true)
		for _ = 1, 4 do f.tick() end; f.tick(0.26); f.tick()
		eq(f.controller.phase, "CUTTING"); eq(f.count("SOLVE"), 1)
	end
	function f.done()
		f.solve(); f.tick(2.81); f.tick(); eq(f.controller.phase, "VERIFYING"); eq(f.count("DONE"), 1)
	end
	function f.video()
		f.state.active, f.state.videoOpen, f.state.videoReady = false, true, true
		f.state.cuts = f.state.cuts + 1
		f.tick()
	end
	return f
end

test("finite, phrase and currency policies remain strict", function()
	eq(Policy.finite(0 / 0), false); eq(Policy.finite(math.huge), false); eq(Policy.finite("12"), false); eq(Policy.finite(0), true)
	eq(Policy.phrase("ClipTok", "clip"), false); eq(Policy.phrase("chair", "hair"), false); eq(Policy.phrase("Call to chair", "chair"), true)
	eq(Policy.cashAmount("$1,250"), 1250); eq(Policy.cashAmount("Cash: 1.5K"), 1500); eq(Policy.cashAmount("<b>$1,234.50</b>"), 1234.5)
end)
for _, text in ipairs({ "Tier 5 Level 10", "R$49", "Robux $49", "$1,2", "$1,000,00", "$1000,000", "$1e6", "$1T", "$1.2.3", "$-50", "$1kk" }) do
	test("unsafe/ambiguous price is not cash: " .. text, function() eq(Policy.cashAmount(text), nil) end)
end
test("reserve and unknown balance are enforced", function()
	eq(Policy.canSpend(nil, 1000, 0), false); eq(Policy.canSpend(500, nil, 0), false)
	eq(Policy.canSpend(501, 1000, 500), false); eq(Policy.canSpend(500, 1000, 500), true)
end)
test("OFF never loads or dispatches a native action", function()
	local f = fixture(); for _ = 1, 300 do f.tick() end; eq(#f.calls, 0); eq(f.controller.engine, "native-client")
end)
test("already-active haircut is solved, not left in MANUAL_SESSION", function()
	local f = fixture(); f.solve(); eq(f.count("NEXT"), 0); eq(f.controller.metrics.started, 1); eq(f.controller.metrics.solved, 1)
end)
test("idle controller uses client Next then solves the opened cut", function()
	local f = fixture(); f.controller:setEnabled(true)
	for _ = 1, 7 do f.tick() end; f.tick(0.26); f.tick()
	eq(f.count("INIT"), 1); eq(f.count("NEXT"), 1); eq(f.count("SOLVE"), 1); eq(f.controller.phase, "CUTTING")
end)
test("no next capability waits for a manually opened cut without remote guesses", function()
	local f = fixture(); f.noNext = true; f.controller:setEnabled(true)
	for _ = 1, 6 do f.tick() end
	eq(f.controller.phase, "WAIT_CUSTOMER"); eq(f.count("NEXT"), 0)
	f.state.active = true; f.tick(); f.tick(0.26); f.tick(); eq(f.count("SOLVE"), 1)
end)
test("repeated enable sync cannot indefinitely extend discovery", function()
	local f = fixture(); f.available = false
	for _ = 1, 25 do f.controller:setEnabled(true); f.tick(1) end
	eq(f.controller.phase, "BLOCKED"); eq(#f.calls, 0)
end)
test("INIT remains single-flight while modules yield", function()
	local f = fixture(); f.hang.INIT = true; f.controller:setEnabled(true)
	for _ = 1, 200 do f.tick(0.001) end
	eq(f.count("INIT"), 1); eq(f.count("SOLVE"), 0)
end)
test("missing API error blocks, not a fallback PayCut", function()
	local f = fixture(); f.errors.INIT = "missing autoPerfect"; f.controller:setEnabled(true); f.tick(); f.tick()
	eq(f.controller.phase, "BLOCKED"); eq(f.count("NEXT"), 0); eq(f.count("DONE"), 0)
end)
test("solver runs once across hundreds of frames", function()
	local f = fixture(); f.solve(); for _ = 1, 250 do f.tick(0.001) end
	eq(f.count("SOLVE"), 1); eq(f.count("DONE"), 0)
end)
test("Done never precedes solver or minimum active duration", function()
	local f = fixture(); f.solve(); local since = f.controller.session.since
	f.tick(since + 2.79 - f.time); eq(f.count("DONE"), 0); f.tick(0.02); eq(f.count("DONE"), 1)
	local last = f.calls[#f.calls]; eq(last.kind, "DONE"); assert(last.at - since >= 2.8)
end)
test("solver completion has a settle interval before Done", function()
	local f = fixture(); f.hang.SOLVE = true; f.state.active = true; f.controller:setEnabled(true)
	f.tick(); f.tick(); f.tick(); f.tick(3)
	local job = f.jobs[#f.jobs]; job.done, job.ok, job.completedAt = true, true, f.time
	f.tick(); eq(f.count("DONE"), 0); f.tick(0.16); eq(f.count("DONE"), 1)
end)
for _, kind in ipairs({ "INIT", "SOLVE", "DONE", "POST", "NEXT" }) do
	test(kind .. " returning false is not success/retried", function()
		local f = fixture(); f.values[kind] = false
		if kind == "INIT" then f.controller:setEnabled(true); f.tick(); f.tick()
		elseif kind == "NEXT" then f.controller:setEnabled(true); for _ = 1, 4 do f.tick() end
		elseif kind == "SOLVE" then f.state.active = true; f.controller:setEnabled(true); for _ = 1, 4 do f.tick() end; f.tick(0.26); f.tick()
		elseif kind == "DONE" then f.solve(); f.tick(2.81); f.tick()
		else f.done(); f.video(); f.tick() end
		eq(f.controller.phase, "BLOCKED"); local calls = f.count(kind); f.tick(100); eq(f.count(kind), calls)
	end)
end
test("exception after attempted Done cannot cause a second Done", function()
	local f = fixture(); f.solve(); f.on.DONE = function() error("handler failed after a side effect") end
	f.tick(3); eq(f.controller.phase, "BLOCKED"); f.tick(100); eq(f.count("DONE"), 1)
end)
test("solver exception never proceeds to Done", function()
	local f = fixture(); f.errors.SOLVE = "solver denied"; f.state.active = true; f.controller:setEnabled(true)
	for _ = 1, 5 do f.tick() end; f.tick(0.26); f.tick(); f.tick(30)
	eq(f.controller.phase, "BLOCKED"); eq(f.count("DONE"), 0)
end)
test("Done dispatch is not completion/rating proof", function()
	local f = fixture(); f.done(); eq(f.controller.metrics.submitted, 1); eq(f.controller.metrics.completed, 0); eq(f.controller.metrics.fiveStar, nil)
end)
test("a stuck Done/result blocks without resubmitting or requesting new customers", function()
	local f = fixture(); f.done(); f.tick(26)
	eq(f.controller.phase, "BLOCKED"); eq(f.count("DONE"), 1); eq(f.count("NEXT"), 0)
end)
test("Cuts can increase but Finish/video must not be skipped when ClipTok exists", function()
	local f = fixture(); f.done(); f.state.active = false; f.state.cuts = 1; f.tick(5)
	eq(f.controller.phase, "VERIFYING"); eq(f.count("NEXT"), 0); eq(f.controller.metrics.completed, 0)
end)
test("ClipTok after Done is an observed client outcome, not a five-star receipt", function()
	local f = fixture(); f.done(); f.video(); eq(f.controller.metrics.completed, 1); eq(f.count("POST"), 1)
	eq(f.controller.metrics.fiveStar, nil)
end)
test("not-ready video is not posted early", function()
	local f = fixture(); f.done(); f.state.active = false; f.state.videoOpen = true; f.tick()
	for _ = 1, 20 do f.tick(0.1) end; eq(f.count("POST"), 0); eq(f.count("NEXT"), 0)
	f.state.videoReady = true; f.tick(); eq(f.count("POST"), 1)
end)
test("post happens once and Next waits for game posted state", function()
	local f = fixture(); f.autoPost = false; f.done(); f.video()
	for _ = 1, 30 do f.tick(0.1) end
	eq(f.count("POST"), 1); eq(f.count("NEXT"), 0); eq(f.controller.metrics.posted, 0)
	f.state.videoPosted = true; f.tick(); f.tick(1.21); eq(f.count("NEXT"), 1); eq(f.controller.metrics.posted, 1)
end)
test("Next that fails to activate client blocks without another Next", function()
	local f = fixture(); f.autoActivate = false; f.controller:setEnabled(true)
	for _ = 1, 5 do f.tick() end
	eq(f.count("NEXT"), 1); f.tick(21); eq(f.controller.phase, "BLOCKED"); eq(f.count("NEXT"), 1)
end)
test("video closing unexpectedly cannot silently start a new session", function()
	local f = fixture(); f.autoPost = false; f.done(); f.video(); f.tick(); f.state.videoOpen = false; f.tick()
	eq(f.controller.phase, "BLOCKED"); eq(f.count("NEXT"), 0)
end)
test("complete native lifecycle can repeat without duplicate solve/done/post", function()
	local f = fixture(); f.solve()
	for count = 1, 25 do
		f.tick(2.81); f.tick(); f.video(); f.tick(); f.tick(1.21); f.tick(); f.tick(0.26); f.tick()
		eq(f.count("DONE"), count); eq(f.count("POST"), count); eq(f.count("NEXT"), count); eq(f.count("SOLVE"), count + 1)
	end
	eq(f.controller.metrics.completed, 25); eq(f.controller.metrics.posted, 25)
end)
test("OFF pauses same active session and never dispatches Done", function()
	local f = fixture(); f.solve(); f.controller:setEnabled(false); f.tick(20)
	eq(f.count("DONE"), 0); f.controller:setEnabled(true); f.tick(); f.tick()
	eq(f.count("DONE"), 1); eq(f.count("SOLVE"), 1); eq(f.count("NEXT"), 0)
end)
for _, mode in ipairs({ "paused", "dead" }) do
	test("hanging native operation is cleaned while " .. mode, function()
		local f = fixture(); f.hang.INIT = true; f.controller:setEnabled(true); f.tick()
		if mode == "paused" then f.controller:setEnabled(false) else f.state.alive = false end
		f.tick(9); eq(f.controller.phase, "BLOCKED"); eq(f.jobs[1].cancelled, true)
	end)
end
test("late job response cannot be accepted on resume", function()
	local f = fixture(); f.hang.INIT = true; f.controller:setEnabled(true); f.tick(); f.controller:setEnabled(false)
	f.time = 9; local job = f.jobs[1]; job.done, job.ok, job.completedAt = true, true, 9
	f.controller:setEnabled(true); f.tick(); eq(f.controller.phase, "BLOCKED"); eq(f.controller.ready, false)
end)
test("destroy cancels pending work and makes late completion inert", function()
	local f = fixture(); f.hang.INIT = true; f.controller:setEnabled(true); f.tick(); f.controller:destroy()
	local job = f.jobs[1]; eq(job.cancelled, true); job.done, job.ok = true, true
	f.controller:setEnabled(true); f.tick(20); eq(f.count("INIT"), 1); eq(f.count("SOLVE"), 0)
end)
test("respawn invalidates a managed haircut rather than applying to a new character", function()
	local f = fixture(); f.solve(); f.state.alive = false; f.tick(3); eq(f.count("DONE"), 0)
	f.state.character, f.state.alive = {}, true; f.tick(); eq(f.controller.phase, "BLOCKED"); eq(f.count("DONE"), 0)
end)
test("read exceptions release the worker lock and block", function()
	local f = fixture(); f.on.read = function() error("client state unavailable") end; f.controller:setEnabled(true); f.tick()
	eq(f.controller.busy, false); eq(f.controller.phase, "BLOCKED")
end)
test("reentrant callbacks cannot overlap solve/done actions", function()
	local f = fixture(); f.on.SOLVE = function() f.controller:step() end; f.on.DONE = f.on.SOLVE
	f.done(); eq(f.count("SOLVE"), 1); eq(f.count("DONE"), 1); eq(f.controller.busy, false)
end)
test("closing a cut before Done cannot apply its pending action to another cut", function()
	local f = fixture(); f.solve(); f.state.active = false; f.tick()
	eq(f.controller.phase, "BLOCKED"); eq(f.count("DONE"), 0)
end)
test("rescan is explicit and OFF-only", function()
	local f = fixture(); f.solve(); eq(f.controller:reset(), false)
	f.controller:setEnabled(false); eq(f.controller:reset(), true); eq(f.controller.ready, false); eq(f.controller.session, nil)
end)
test("only same-engine counters can migrate, never old fabricated rating counters", function()
	local f = fixture(); f.controller:restoreMetrics({ metrics = { submitted = 90, fiveStar = 90 } }); eq(f.controller.metrics.submitted, 0)
	f.controller:restoreMetrics({ engine = "native-client", metrics = { submitted = 2, completed = 1, errors = -1 } })
	eq(f.controller.metrics.submitted, 2); eq(f.controller.metrics.completed, 1); eq(f.controller.metrics.errors, 0)
end)
test("history and pending jobs stay bounded in deterministic lifecycle traces", function()
	local seed = 81723
	local function random(limit) seed = seed * 48271 % 2147483647; return seed % limit + 1 end
	for _ = 1, 100 do
		local f = fixture(); f.autoActivate, f.autoPost = false, false; local done = {}
		f.controller:setEnabled(true)
		for _ = 1, 180 do
			local event = random(16)
			if event == 1 then f.controller:setEnabled(not f.controller.enabled)
			elseif event == 2 then f.state.alive = false
			elseif event == 3 then f.state.alive = true
			elseif event == 4 then f.state.character = {}
			elseif event == 5 and not f.controller.enabled then f.controller:reset()
			elseif event == 6 then f.state.active = true
			elseif event == 7 then f.state.active = false
			elseif event == 8 then f.state.videoOpen = not f.state.videoOpen
			elseif event == 9 then f.state.videoReady = true
			elseif event == 10 then f.state.videoPosted = true
			elseif event == 11 then f.state.cuts = f.state.cuts + 1 end
			local before, enabled, alive = #f.calls, f.controller.enabled, f.state.alive
			f.tick(random(50) / 30)
			if not enabled or not alive then eq(#f.calls, before) end
			for index = before + 1, #f.calls do
				local call = f.calls[index]
				if call.kind == "DONE" then assert(not done[call.cut], "duplicate Done within a managed session"); done[call.cut] = true end
			end
			local pending = 0
			for _, job in ipairs(f.jobs) do if not job.done and not job.cancelled then pending = pending + 1 end end
			assert(pending <= 1); assert(#f.controller.history <= 40)
		end
	end
end)
test("BLOCKED cannot be overwritten by a synchronous native callback or status update", function()
	local f = fixture(); f.solve(); f.on.DONE = function() f.controller:block("async client error") end
	f.tick(3); eq(f.controller.phase, "BLOCKED"); eq(f.controller.request, nil)
	f.controller:status("READY", "must not erase the failure"); eq(f.controller.phase, "BLOCKED")
	f.controller:setEnabled(false); eq(f.controller:reset(), true); eq(f.controller.phase, "DISCOVER")
end)
test("native Done readiness can arrive late without an extra solve", function()
	local f = fixture(); f.solve(); f.state.doneReady = false; f.tick(3)
	eq(f.controller.phase, "WAIT_DONE"); eq(f.count("DONE"), 0)
	f.state.doneReady = true; f.tick(); eq(f.count("DONE"), 1); eq(f.count("SOLVE"), 1)
end)
test("native UI and Done readiness timeouts stop without guessing a button", function()
	local f = fixture(); f.state.active, f.state.uiReady = true, false; f.controller:setEnabled(true)
	for _ = 1, 4 do f.tick() end; eq(f.controller.phase, "WAIT_UI"); f.tick(26); eq(f.controller.phase, "BLOCKED"); eq(f.count("SOLVE"), 0)
	f = fixture(); f.solve(); f.state.doneReady = false; f.tick(3); f.tick(26)
	eq(f.controller.phase, "BLOCKED"); eq(f.count("DONE"), 0)
end)
test("confirmed original Finish dialog waits for user without spawning customers", function()
	local f = fixture(); f.done(); f.state.dialogOpen = true; f.tick(40)
	eq(f.controller.phase, "WAIT_FINISH"); eq(f.count("NEXT"), 0)
	f.state.dialogOpen = false; f.video(); eq(f.count("POST"), 1)
end)
test("active client state settles before the single solver call", function()
	local f = fixture(); f.state.active = true; f.controller:setEnabled(true)
	f.tick(); f.tick(); f.tick(); eq(f.controller.phase, "WAIT_SOLVER"); eq(f.count("SOLVE"), 0)
	local since = f.controller.session.since
	f.tick(0.24); eq(f.count("SOLVE"), 0); f.tick(0.011); eq(f.count("SOLVE"), 1)
	assert(f.calls[#f.calls].at - since >= 0.25)
end)
test("a missing automatic Done route waits visibly, then stops without re-solving", function()
	local f = fixture(); f.solve(); f.state.doneDispatchReady = false; f.state.doneReason = "Use original Done manually"
	f.tick(3); eq(f.controller.phase, "WAIT_DONE"); eq(f.controller.detail, f.state.doneReason)
	eq(f.count("SOLVE"), 1); eq(f.count("DONE"), 0); f.tick(26)
	eq(f.controller.phase, "BLOCKED"); eq(f.count("DONE"), 0); eq(f.count("NEXT"), 0)
end)
test("native video after manual Done is recognized without a script Done submission", function()
	local f = fixture(); f.solve(); f.state.doneDispatchReady = false; f.tick(3)
	f.state.active, f.state.videoOpen, f.state.videoReady, f.state.cuts = false, true, true, 1; f.tick(); f.tick()
	eq(f.count("DONE"), 0); eq(f.count("SOLVE"), 1); eq(f.count("POST"), 1)
	eq(f.controller.metrics.completed, 1); eq(f.controller.metrics.submitted, 0)
end)
test("native Finish after manual Done can wait beyond timeout without duplicate Done", function()
	local f = fixture(); f.solve(); f.state.active, f.state.dialogOpen, f.state.cuts = false, true, 1
	f.tick(3); f.tick(40); eq(f.controller.phase, "WAIT_FINISH"); eq(f.count("DONE"), 0); eq(f.count("NEXT"), 0)
	f.state.dialogOpen, f.state.videoOpen, f.state.videoReady = false, true, true; f.tick()
	eq(f.count("POST"), 1); eq(f.controller.metrics.completed, 1); eq(f.controller.metrics.submitted, 0)
end)
test("counter changes during a still-active cut are not treated as external Done", function()
	local f = fixture(); f.solve(); f.state.cuts = 1; f.tick(3)
	eq(f.controller.phase, "BLOCKED"); eq(f.count("DONE"), 0); eq(f.count("NEXT"), 0)
end)
test("an unsolved replacement/result cannot bypass native session identity checks", function()
	local f = fixture(); f.hang.SOLVE = true; f.state.active = true; f.controller:setEnabled(true)
	for _ = 1, 4 do f.tick() end; f.tick(0.26); eq(f.count("SOLVE"), 1)
	f.state.active, f.state.videoOpen, f.state.videoReady = false, true, true; f.tick()
	eq(f.controller.phase, "BLOCKED"); eq(f.count("DONE"), 0); eq(f.count("POST"), 0); eq(f.count("NEXT"), 0)
end)
test("unknown video after Done cannot use Cuts alone to start another customer", function()
	local f = fixture(); f.done(); f.state.active, f.state.videoKnown, f.state.cuts = false, false, 1; f.tick(3)
	eq(f.controller.phase, "WAIT_VIDEO"); eq(f.count("NEXT"), 0); eq(f.count("DONE"), 1)
	f.tick(26); eq(f.controller.phase, "BLOCKED"); eq(f.count("NEXT"), 0); eq(f.count("DONE"), 1)
end)
test("missing post API can observe manual posted state without inventing a Post receipt", function()
	local f = fixture(); f.done(); f.state.videoCanPost = false; f.video()
	eq(f.controller.phase, "WAIT_POST"); eq(f.count("POST"), 0)
	f.state.videoPosted = true; f.tick(); f.tick(1.21); eq(f.count("NEXT"), 1)
	eq(f.controller.metrics.posted, 0); eq(f.controller.metrics.completed, 1)
end)
-- v3.3.1: reproduce the user's real OFF -> finished -> ON lifecycle. The
-- native state transitions below are from the report; these are still mocks.
test("reported completed haircut while OFF can resume without a sticky block", function()
	local f = fixture(); f.state.videoKnown, f.state.dialogOpen = true, false; f.done()
	f.state.active, f.state.cuts = false, 1 -- Done returned, Finish closed, ClipTok closed
	f.controller:setEnabled(false); local actions = #f.calls; f.tick(); f.tick(1.3)
	eq(f.controller.blocked, nil); eq(f.controller.session, nil); eq(f.controller.request, nil); eq(#f.calls, actions)
	eq(f.controller.metrics.completed, 0) -- a closed UI is not a witnessed ClipTok result/rating
	f.controller:setEnabled(true); for _ = 1, 4 do f.tick() end; f.tick(0.26); f.tick()
	eq(f.count("NEXT"), 1); eq(f.count("SOLVE"), 2); eq(f.count("DONE"), 1); eq(f.controller.phase, "CUTTING")
end)
test("paused Finish can complete after a long OFF period without duplicating Done", function()
	local f = fixture(); f.done(); f.state.dialogOpen, f.state.active = true, false
	f.controller:setEnabled(false); f.tick(50); eq(f.count("NEXT"), 0); eq(f.count("DONE"), 1); assert(f.controller.phase ~= "BLOCKED")
	f.controller:setEnabled(true); f.tick(); eq(f.controller.phase, "WAIT_FINISH")
	f.state.dialogOpen, f.state.videoOpen, f.state.videoReady = false, true, true; f.tick(); f.tick()
	eq(f.count("POST"), 1); eq(f.count("DONE"), 1); eq(f.controller.metrics.completed, 1)
end)
test("OFF observes results but never posts or requests a new customer", function()
	local f = fixture(); f.done(); f.state.active, f.state.videoOpen, f.state.videoReady = false, true, true
	f.controller:setEnabled(false); f.tick(); f.tick(60)
	eq(f.controller.session, nil); assert(f.controller.video); eq(f.controller.metrics.completed, 1)
	eq(f.count("POST"), 0); eq(f.count("NEXT"), 0); assert(f.controller.phase ~= "BLOCKED")
	f.controller:setEnabled(true); f.tick(); eq(f.count("POST"), 1); eq(f.count("DONE"), 1)
end)
test("completed solver responses are consumed while OFF, without issuing Done", function()
	local f = fixture(); f.state.active = true; f.controller:setEnabled(true)
	for _ = 1, 4 do f.tick() end; f.tick(0.26); eq(f.count("SOLVE"), 1); assert(f.controller.request)
	f.controller:setEnabled(false); f.tick(); eq(f.controller.request, nil); eq(f.controller.session.solved, true)
	eq(f.controller.metrics.solved, 1); eq(f.count("DONE"), 0)
	f.controller:setEnabled(true); f.tick(3); f.tick(); eq(f.count("SOLVE"), 1); eq(f.count("DONE"), 1)
end)
test("closing a paused pre-Done cut retires its latch before a fresh solver", function()
	local f = fixture(); f.solve(); f.controller:setEnabled(false); f.state.active = false; f.tick()
	assert(f.controller.phase ~= "BLOCKED"); eq(f.controller.session, nil); eq(f.count("DONE"), 0)
	f.state.active, f.state.cuts = true, 1; f.controller:setEnabled(true); f.tick(); f.tick(0.26); f.tick()
	eq(f.count("SOLVE"), 2); eq(f.count("DONE"), 0)
end)
test("a genuine solver error is not silently cleared by OFF ON", function()
	local f = fixture(); f.errors.SOLVE = "actual solver error"; f.state.active = true; f.controller:setEnabled(true)
	for _ = 1, 4 do f.tick() end; f.tick(0.26); f.tick(); eq(f.controller.phase, "BLOCKED")
	f.controller:setEnabled(false); f.state.active, f.state.dialogOpen, f.state.videoKnown = false, false, true; f.tick(60)
	f.controller:setEnabled(true); f.tick(); eq(f.controller.phase, "BLOCKED"); eq(f.count("DONE"), 0); eq(f.count("NEXT"), 0)
end)
test("a counter increment before paused CutStation closes cannot re-run the old solver", function()
	local f = fixture(); f.done(); f.state.videoKnown, f.state.dialogOpen, f.state.cuts = true, false, 1
	f.controller:setEnabled(false); f.tick(); f.controller:setEnabled(true); f.tick(); f.tick(0.3)
	eq(f.controller.phase, "WAIT_PAUSED_STATE"); eq(f.count("SOLVE"), 1); eq(f.count("DONE"), 1); eq(f.count("NEXT"), 0)
	f.state.active = false; f.tick(); f.tick(1.3); eq(f.count("NEXT"), 1); eq(f.count("DONE"), 1)
end)
for _, kind in ipairs({ "INIT", "DONE", "POST", "NEXT" }) do
	test("completed " .. kind .. " dispatch is consumed once if OFF precedes its next tick", function()
		local f = fixture()
		if kind == "INIT" then f.controller:setEnabled(true); f.tick()
		elseif kind == "DONE" then f.solve(); f.tick(3)
		elseif kind == "POST" then f.done(); f.video()
		else f.autoActivate = false; f.controller:setEnabled(true); f.tick(); f.tick(); f.tick() end
		eq(f.controller.requestKind, kind); local actions = #f.calls
		f.controller:setEnabled(false); f.tick(); f.tick(10)
		eq(f.controller.request, nil); eq(#f.calls, actions); assert(f.controller.phase ~= "BLOCKED")
		if kind == "INIT" then eq(f.controller.ready, true)
		elseif kind == "DONE" then eq(f.controller.metrics.submitted, 1)
		elseif kind == "POST" then eq(f.controller.metrics.posted, 1); eq(f.count("POST"), 1)
		else eq(f.controller.nextIssued, true); eq(f.count("NEXT"), 1) end
	end)
end
test("Next wait budget does not expire merely because Auto spent a long time OFF", function()
	local f = fixture(); f.autoActivate = false; f.controller:setEnabled(true); for _ = 1, 4 do f.tick() end
	f.controller:setEnabled(false); f.tick(100); f.controller:setEnabled(true); f.tick()
	eq(f.controller.phase, "WAIT_CUSTOMER"); eq(f.count("NEXT"), 1)
	f.state.active = true; f.tick(); f.tick(0.26); f.tick(); eq(f.count("SOLVE"), 1); eq(f.count("NEXT"), 1)
end)
test("Post confirmation observed while OFF is counted once and never posted again", function()
	local f = fixture(); f.autoPost = false; f.done(); f.video(); f.controller:setEnabled(false); f.tick()
	f.state.videoPosted = true; f.tick(); f.tick(20); eq(f.controller.metrics.posted, 1); eq(f.count("POST"), 1); eq(f.count("NEXT"), 0)
	f.controller:setEnabled(true); f.tick(); eq(f.count("NEXT"), 1); eq(f.count("POST"), 1); eq(f.controller.metrics.completed, 1)
end)
test("a yielding native Done cannot be mistaken for idle simply because every UI is closed", function()
	local f = fixture(); f.done(); f.state.active, f.state.videoKnown, f.state.dialogOpen, f.state.doneBusy = false, true, false, true
	f.controller:setEnabled(false); f.tick(60); f.controller:setEnabled(true); f.tick()
	eq(f.controller.phase, "WAIT_NATIVE_DONE"); assert(f.controller.session); eq(f.count("NEXT"), 0); eq(f.count("DONE"), 1)
	f.state.doneBusy = false; f.tick(); f.tick(1.3); eq(f.count("NEXT"), 1); eq(f.count("DONE"), 1)
end)
test("OFF ON between two heartbeats still reconciles a finished cut before new dispatch", function()
	local f = fixture(); f.done(); f.state.active, f.state.videoKnown, f.state.dialogOpen = false, true, false
	f.controller:setEnabled(false); f.controller:setEnabled(true); f.tick()
	eq(f.controller.phase, "WAIT_SETTLE"); eq(f.count("NEXT"), 0); eq(f.count("DONE"), 1)
	f.tick(1.3); eq(f.count("NEXT"), 1); eq(f.count("DONE"), 1); eq(f.controller.metrics.completed, 0)
end)
test("repeated pause result and manual-next cycles never duplicate solve Done or Post", function()
	local f = fixture(); f.solve()
	for index = 1, 20 do
		f.tick(3); f.tick(); eq(f.count("DONE"), index)
		f.state.active, f.state.videoOpen, f.state.videoReady, f.state.videoPosted = false, true, true, false
		f.controller:setEnabled(false); f.tick(); eq(f.count("POST"), index - 1)
		f.controller:setEnabled(true); f.tick(); eq(f.count("POST"), index)
		f.controller:setEnabled(false); f.tick(); f.tick(1.3); eq(f.count("NEXT"), 0)
		-- Player closes the result and starts a cut during OFF.
		f.state.videoOpen, f.state.active, f.state.cuts = false, true, index; f.tick()
		f.controller:setEnabled(true); f.tick(); f.tick(0.26); f.tick()
		eq(f.count("SOLVE"), index + 1); eq(f.controller.metrics.completed, index); eq(f.controller.metrics.posted, index)
		assert(f.controller.phase ~= "BLOCKED")
	end
end)
print(string.format("Core tests: %d passed, %d failed", passed, failed))
assert(failed == 0, tostring(failed) .. " core test(s) failed")
