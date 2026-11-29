-- Barber Empire | PlaceId 129516203408961 | v3.3.1
-- Standalone client script. Research, protocol limits, and tests: docs/BarberEmpire.md.
-- Native CutStation solver + original Done handler. No fabricated rating/payment payload.
-- No random remote calls or score hooks. Done follows the native solver, never a raw rating submission.

-- BEGIN TESTABLE CORE
-- This section has no Roblox/executor dependencies. Tests run this exact source.
local Policy = {}

function Policy.finite(value)
	return type(value) == "number" and value == value and math.abs(value) < math.huge
end

function Policy.normalize(value)
	local text = tostring(value or ""):gsub("<[^>]->", ""):lower()
	return (text:gsub("[%p%c]", " "):gsub("%s+", " "):match("^%s*(.-)%s*$"))
end

function Policy.phrase(text, phrase)
	return (" " .. Policy.normalize(text) .. " "):find(" " .. Policy.normalize(phrase) .. " ", 1, true) ~= nil
end

function Policy.cashAmount(text)
	if type(text) ~= "string" then return nil end
	local lower = text:gsub("<[^>]->", ""):lower()
	if lower:find("robux", 1, true) or lower:find("r$", 1, true) then return nil end
	-- A currency marker is mandatory: a level, tier, or countdown is NOT a price.
	local amount, rest = lower:match("%$%s*(%d[%d,%.]*)(.*)")
	if not amount then amount, rest = lower:match("cash%s*:?%s*(%d[%d,%.]*)(.*)") end
	if not amount then return nil end
	local suffix, trailing = rest:match("^%s*([kmb])(.*)")
	if suffix then
		if trailing:match("^[%a%d%.]") then return nil end
	elseif rest:match("^[%a%d%.]") then
		return nil -- e.g. $1e6 or $1T must not be mistaken for $1
	end
	local integer = amount:match("^([^%.]+)")
	if integer:find(",", 1, true) then
		local first, remaining = integer:match("^(%d%d?%d?),(.*)$")
		if not first then return nil end
		for group in (remaining .. ","):gmatch("(.-),") do
			if not group:match("^%d%d%d$") then return nil end
		end
	end
	local cleaned = amount:gsub(",", "")
	if not cleaned:match("^%d+%.?%d*$") then return nil end
	local number = tonumber(cleaned)
	local multiplier = ({ k = 1e3, m = 1e6, b = 1e9 })[suffix] or 1
	number = number and number * multiplier
	if not Policy.finite(number) or number < 0 then return nil end
	return number
end

function Policy.canSpend(cost, balance, reserve)
	return Policy.finite(cost) and cost >= 0 and Policy.finite(balance)
		and Policy.finite(reserve) and reserve >= 0 and balance - cost >= reserve
end

local function newAutoCutController(ports, overrides)
	-- The game client, not a guessed PayCut payload, owns cutting and scoring.
	local config = { operationTimeout = 8, discoveryTimeout = 20, retrySeconds = 2,
		minCutSeconds = 2.8, solverSettleSeconds = 0.25, nextTimeout = 20, resultTimeout = 25, cooldown = 1.2 }
	for key, value in pairs(overrides or {}) do
		assert(config[key] and Policy.finite(value) and value > 0, "Invalid controller setting: " .. tostring(key))
		config[key] = value
	end
	local self = { engine = "native-client", alive = true, enabled = false, busy = false, ready = false,
		phase = "DISCOVER", detail = "Auto Cut OFF. Adapter client belum dimuat.", history = {},
		request = nil, requestKind = nil, session = nil, video = nil, nextIssued = false,
		nextAt = 0, discoveryAt = ports.now(), character = nil, cutSerial = 0, pausePending = false,
		metrics = { started = 0, solved = 0, submitted = 0, completed = 0, posted = 0, errors = 0 } }

	function self:status(phase, detail)
		if self.blocked and phase ~= "BLOCKED" then return end -- async game callback errors are sticky until explicit reset
		if self.phase == phase and self.detail == detail then return end
		self.phase, self.detail = phase, detail
		table.insert(self.history, { at = ports.now(), phase = phase, detail = detail })
		if #self.history > 40 then table.remove(self.history, 1) end
		if ports.changed then pcall(ports.changed, phase, detail) end
	end

	function self:cancelRequest()
		if self.request and self.request.cancel then pcall(self.request.cancel) end
		self.request, self.requestKind = nil, nil
	end

	function self:block(reason)
		self:cancelRequest()
		if not self.blocked then self.metrics.errors = self.metrics.errors + 1 end
		self.blocked = true
		self:status("BLOCKED", reason)
	end

	function self:setEnabled(value)
		local desired = value == true
		if not self.alive or self.enabled == desired then return end
		self.enabled = desired
		if not desired then
			self.pausePending, self.pauseIdleAt, self.pauseUnknownAt = true, nil, nil
			self.pauseSawInactive = self.lastSnapshot ~= nil and self.lastSnapshot.active == false
		elseif self.pausePending then self:refreshWaits(ports.now()) end
		if desired and not self.ready and self.phase ~= "BLOCKED" then
			self.discoveryAt, self.nextAt = ports.now(), 0
		end
	end

	function self:reset()
		if self.enabled or self.busy then return false, "Matikan Auto Cut dahulu." end
		self:cancelRequest()
		self.session, self.video, self.nextIssued, self.character = nil, nil, false, nil
		self.ready, self.discoveryAt, self.nextAt, self.uiWaitAt = false, ports.now(), 0, nil
		self.blocked, self.pausePending, self.pauseIdleAt, self.pauseUnknownAt, self.pauseSawInactive = false, false, nil, nil, nil
		self:status("DISCOVER", "Rescan siap. Pastikan sesi lama benar-benar selesai sebelum ON.")
		return true
	end

	function self:restoreMetrics(previous)
		if type(previous) ~= "table" or previous.engine ~= self.engine or type(previous.metrics) ~= "table" then return end
		for key in pairs(self.metrics) do
			local value = previous.metrics[key]
			if Policy.finite(value) and value >= 0 then self.metrics[key] = value end
		end
	end

	function self:restoreLegacyPause(previous)
		local prefix = "Sesi berubah/selesai saat Auto Cut OFF."
		if type(previous) ~= "table" or previous.engine ~= self.engine or previous.phase ~= "BLOCKED"
			or type(previous.detail) ~= "string" or previous.detail:sub(1, #prefix) ~= prefix
			or previous.busy == true or previous.request ~= nil or previous.nextIssued == true
			or type(previous.session) ~= "table" or previous.session.doneIssued ~= true then return false end
		-- Only the specific 3.3.0 false pause block is migrated. Preserve the Done
		-- latch until fresh native state is read; never replay the old submission.
		self.session = table.clone(previous.session)
		self.video = type(previous.video) == "table" and table.clone(previous.video) or nil
		self.character = previous.character
		self.cutSerial = Policy.finite(previous.cutSerial) and math.max(0, previous.cutSerial) or 0
		self.pausePending = true
		self:status("DISCOVER", "Block pause v3.3.0 dipulihkan. ON memvalidasi ulang state game dengan latch Done lama tetap tersimpan.")
		return true
	end

	function self:destroy()
		self.alive, self.enabled = false, false
		self:cancelRequest()
	end

	function self:begin(kind, job)
		if self.blocked then
			if type(job) == "table" and job.cancel then pcall(job.cancel) end
			return false
		end
		assert(not self.request, "Concurrent native action prevented")
		assert(type(job) == "table", "Native action did not return a job: " .. kind)
		self.request, self.requestKind, self.requestAt = job, kind, ports.now()
	end

	function self:consumeRequest(whilePaused)
		local job, kind = self.request, self.requestKind
		if not job then return true end
		local completedAt = job.completedAt or ports.now()
		if (job.done and completedAt - self.requestAt >= config.operationTimeout)
			or (not job.done and ports.now() - self.requestAt >= config.operationTimeout) then
			self:block(kind .. " timeout; hasil belum pasti. Tidak mengulang aksi otomatis. Salin Laporan Auto Cut.")
			return false
		end
		if (not self.enabled and not whilePaused) or not job.done then return false end
		self.request, self.requestKind = nil, nil
		if not job.ok or job.value == false then
			self:block(kind .. " gagal: " .. tostring(job.error or "API mengembalikan false") .. ". Salin Laporan Auto Cut.")
			return false
		end
		if kind == "INIT" then
			self.ready = true
			self:status("READY", "CutStation siap. Auto Cut juga dapat memproses haircut aktif.")
			return false -- read native state on the next tick, after the binding exists
		elseif kind == "SOLVE" then
			assert(self.session, "Cut session disappeared during solver")
			self.session.solved, self.session.solvedAt = true, ports.now()
			self.metrics.solved = self.metrics.solved + 1
			self:status("CUTTING", "autoPerfect selesai dipanggil; menunggu waktu minimum sebelum Done asli.")
		elseif kind == "DONE" then
			assert(self.session, "Cut session disappeared during Done")
			self.metrics.submitted = self.metrics.submitted + 1
			self:status("VERIFYING", "Done asli dipanggil sekali. Menunggu hasil/dialog game, bukan mengirim rating palsu.")
		elseif kind == "POST" then
			self:status("POST_CUT", "Post dikirim melalui ClipTok asli; menunggu UI mengonfirmasi posted.")
		elseif kind == "NEXT" then
			self:status("WAIT_CUSTOMER", "Alur pelanggan asli dipanggil sekali; menunggu CutStation aktif.")
		end
		return true
	end

	-- Pausing relinquishes dispatch, not observation. Consume finished jobs and
	-- retire stale ownership without calling solve/Done/Post/Next while OFF.
	function self:refreshWaits(now)
		if self.session then
			self.session.doneWaitAt = nil
			if self.session.doneIssued then self.session.resultWaitAt = now end
		end
		if self.video then self.video.since = now end
		if self.nextIssued then self.nextIssuedAt = now end
		self.uiWaitAt = nil
	end

	function self:observeExternalDone(state, now)
		local prior = self.session
		if prior and prior.solved and not prior.doneIssued and not state.active
			and (state.videoOpen or state.dialogOpen == true or (Policy.finite(state.cuts)
				and Policy.finite(prior.baselineCuts) and state.cuts > prior.baselineCuts)) then
			prior.doneIssued, prior.doneAt, prior.externalDone = true, now, true
			self:status("VERIFYING", "Done/progres game teramati setelah solver, tanpa dispatch Done script. Tidak mengirim ulang.")
		end
	end

	function self:observeVideo(state, now)
		if self.session then
			if self.session.doneIssued then self.metrics.completed = self.metrics.completed + 1 end
			self.session = nil
		end
		self.video = self.video or { since = now }
		local video = self.video
		if state.videoPosted then
			if video.postIssued and not video.counted then self.metrics.posted = self.metrics.posted + 1; video.counted = true end
			video.postedAt = video.postedAt or now
		end
		return video
	end

	function self:retirePaused(state, detail)
		self.session, self.video, self.nextIssued = nil, nil, false
		self.uiWaitAt, self.pauseIdleAt, self.pauseUnknownAt, self.pauseSawInactive, self.nextAt = nil, nil, nil, nil, 0
		self.character = state.character
		if self.enabled then self.pausePending = false end
		-- Deliberately do not count an unseen result or erase a real error.
		self:status("READY", detail)
	end

	function self:observePaused()
		if self.request then
			self:consumeRequest(true)
			if self.blocked then return false end
			if self.request then
				self:status("PAUSED_OPERATION", "Aksi yang sudah dikirim masih berjalan. Tidak memulai aksi baru; menunggu hasil/watchdog.")
				return false
			end
		end
		if not self.ready then
			if self.enabled and not (self.session or self.video or self.nextIssued) then self.pausePending = false end
			return true
		end
		local now, state = ports.now(), ports.snapshot(true)
		self.lastSnapshot = state
		if not state.active then self.pauseSawInactive = true end
		if not self.enabled then self:refreshWaits(now) end
		self:observeExternalDone(state, now)
		if state.dialogOpen == true then
			self.pauseIdleAt, self.pauseUnknownAt = nil, nil
			if self.session and self.session.doneIssued then self.session.resultWaitAt = now end
			self:status(self.enabled and "WAIT_FINISH" or "PAUSED_FINISH", "Finish/produk game masih terbuka. Selesaikan di game; pause tidak membatalkan handler Done.")
			return false
		end
		if state.videoOpen then
			self.pauseIdleAt, self.pauseUnknownAt = nil, nil
			self:observeVideo(state, now)
			if self.enabled then self.pausePending = false end
			self:status("PAUSED_RESULT", "Hasil ClipTok teramati saat pause. Tidak Post/Next selama OFF; ON melanjutkan dari hasil ini.")
			return true
		end
		if state.doneBusy == true then
			self.pauseIdleAt, self.pauseUnknownAt = nil, nil
			self:status("WAIT_NATIVE_DONE", "Handler Done asli masih berjalan. Menunggu game, bukan menjalankan Done atau pelanggan baru.")
			return false
		end
		if self.nextIssued then
			if state.active then
				self.nextIssued, self.video, self.nextAt = false, nil, 0
			else
				self:status("PAUSED_NEXT", "Next/Call sudah pernah dikirim. ON menunggu CutStation; tidak mengirim pelanggan duplikat.")
				if self.enabled then self.pausePending = false end
				return true
			end
		end
		local session = self.session
		local characterChanged = self.character and state.character and self.character ~= state.character
		local counterChanged = session and Policy.finite(session.baselineCuts) and state.cuts ~= session.baselineCuts
		local buttonChanged = session and session.doneButton and state.doneButton and session.doneButton ~= state.doneButton
		if state.active and counterChanged and not characterChanged and not buttonChanged and not self.pauseSawInactive then
			-- Cuts may increment before the old native handler closes CutStation.
			-- A counter alone must not turn that same still-active cut into a fresh solver.
			if self.enabled then
				self.pauseUnknownAt = self.pauseUnknownAt or now
				if now - self.pauseUnknownAt >= config.resultTimeout then
					self:block("Cuts berubah saat pause tanpa transisi sesi yang teramati. Tidak memakai Done/solver lama; salin laporan.")
					return false
				end
			else self.pauseUnknownAt = nil end
			self:status("WAIT_PAUSED_STATE", "Cuts berubah, tetapi CutStation lama masih aktif. Menunggu batas sesi; tidak menjalankan solver atau Done kedua.")
			return false
		end
		if characterChanged or (state.active and (counterChanged or buttonChanged)) or (session and not session.doneIssued and not state.active) then
			self:retirePaused(state, "Sesi lama berakhir/berganti saat pause; latch lama dilepas. ON memakai sesi yang baru, bukan Done lama.")
			return true
		end
		if (session and session.doneIssued and not state.active) or (self.video and not state.active) then
			local quiet = state.videoKnown == true and state.dialogOpen == false
			if quiet then
				self.pauseUnknownAt = nil
				self.pauseIdleAt = self.pauseIdleAt or now
				if now - self.pauseIdleAt >= config.cooldown then
					self:retirePaused(state, "CutStation, Finish, dan ClipTok tertutup stabil setelah pause. Catatan sesi lama dilepas; tidak mengklaim hasil yang tidak teramati.")
					return true
				end
				self:status("WAIT_SETTLE", "Sesi game sudah tertutup; menunggu jeda stabil singkat sebelum melepas catatan Auto lama.")
			else
				self.pauseIdleAt = nil
				if self.enabled then
					self.pauseUnknownAt = self.pauseUnknownAt or now
					if now - self.pauseUnknownAt >= config.resultTimeout then
						self:block("Status Finish/ClipTok setelah pause belum dapat dipastikan. Tidak mengulang Done/Next; salin laporan.")
						return false
					end
				else self.pauseUnknownAt = nil end
				self:status("WAIT_PAUSED_STATE", "CutStation tertutup; menunggu status Finish/ClipTok yang pasti. Manual baca-saja tetap boleh dipilih.")
			end
			return false
		end
		if self.video and state.active then
			self:retirePaused(state, "Hasil lama ditutup dan pelanggan baru aktif saat pause; ON menjalankan solver baru, bukan mengulang Done/Post lama.")
			return true
		end
		self.pauseIdleAt, self.pauseUnknownAt = nil, nil
		self.character = state.character
		if not session or not session.doneIssued then
			if self.enabled then self.pausePending = false end
		end
		if not self.enabled then
			self:status(state.active and "PAUSED_CUT" or "READY", state.active
				and "Auto Cut OFF; haircut aktif boleh diteruskan manual. Sesi yang sama dapat dilanjutkan tanpa solver ganda."
				or "Auto Cut OFF; tidak ada aksi baru. Manual siap, atau ON untuk melanjutkan dari state game terbaru.")
		end
		return true
	end

	function self:nextCustomer(snapshot)
		if ports.now() < self.nextAt then return end
		local job, reason = ports.next(snapshot)
		if not job then
			self.nextAt = ports.now() + config.retrySeconds
			self:status("WAIT_CUSTOMER", reason or "Layani/dekati pelanggan; jalur Next/Call yang aman belum tersedia.")
			return
		end
		self.nextIssued, self.nextIssuedAt = true, ports.now()
		self:begin("NEXT", job)
		self:status("REQUESTING", "Memanggil alur pelanggan client asli, bukan NewCustomer mentah.")
	end

	function self:advance()
		local now, snapshot = ports.now(), ports.snapshot(self.ready)
		self.lastSnapshot = snapshot
		if self.character and snapshot.character and self.character ~= snapshot.character
			and (self.session or self.video or self.request or self.nextIssued) then
			self:block("Karakter berganti saat aksi aktif. Selesaikan sesi lama lalu OFF > Rescan."); return
		end
		if not snapshot.alive then
			self:status("WAIT_CHARACTER", "Menunggu karakter hidup dan HumanoidRootPart."); return
		end
		self.character = snapshot.character
		self:observeExternalDone(snapshot, now)
		local prior = self.session
		if prior and not prior.doneIssued then
			if snapshot.videoOpen or (Policy.finite(prior.baselineCuts) and snapshot.cuts ~= prior.baselineCuts)
				or (prior.doneButton and snapshot.doneButton and prior.doneButton ~= snapshot.doneButton) then
				self:block("Pelanggan/UI berubah sebelum Done. Tidak menerapkan aksi ke sesi pengganti; OFF > selesaikan sesi > Rescan."); return
			end
		end
		if self.request and not self:consumeRequest() then return end
		if self.phase == "BLOCKED" then return end
		if not self.ready then
			if now < self.nextAt then return end
			local job, reason = ports.discover()
			if job then
				self:begin("INIT", job)
				self:status("INITIALIZING", "Memuat CutStation dengan timeout; ClipTok/Finish diisolasi sebagai modul opsional.")
			elseif now - self.discoveryAt >= config.discoveryTimeout then
				self:block("API game belum cocok: " .. tostring(reason) .. ". Salin Laporan Auto Cut.")
			else
				self.nextAt = now + config.retrySeconds
				self:status("DISCOVER", tostring(reason))
			end
			return
		end

		if snapshot.inputBlocked then
			self:status("WAIT_INPUT", snapshot.inputReason or "Tutup chat/menu dan fokuskan game agar Auto Cut dilanjutkan.")
			return
		end
		if snapshot.dialogOpen == true then
			if self.session and self.session.doneIssued then self.session.resultWaitAt = now end
			if self.video then self.video.since = now end
			if self.nextIssued then self.nextIssuedAt = now end
			self:status("WAIT_FINISH", "Finish/produk asli masih terbuka. Selesaikan di game; tidak mengirim solver/Post/Next melewati dialog.")
			return
		end
		if self.nextIssued then
			if snapshot.active and not snapshot.videoOpen then
				self.nextIssued, self.video, self.nextAt = false, nil, 0
			elseif now - self.nextIssuedAt >= config.nextTimeout then
				self:block("Next/Call tidak membuka CutStation dalam batas waktu. Tidak spam pelanggan baru; Salin Laporan Auto Cut."); return
			else
				self:status("WAIT_CUSTOMER", "Menunggu CutStation.isActive() setelah Next/Call; tidak mengulang request."); return
			end
		end

		if snapshot.videoOpen then
			local video = self:observeVideo(snapshot, now)
			if snapshot.videoPosted then
				self:status("WAIT_NEXT", "Video posted pada UI game; menunggu hasil siap lalu Next Customer asli.")
				if now - video.postedAt >= config.cooldown then self:nextCustomer(snapshot) end
			elseif snapshot.videoReady and not video.postIssued and snapshot.videoCanPost == false then
				self:status("WAIT_POST", "Video ready, tetapi API post tidak tersedia. Tekan Post asli game; tidak mengulang haircut/Done.")
			elseif snapshot.videoReady and not video.postIssued then
				video.postIssued = true
				self:begin("POST", ports.post(snapshot))
				self:status("POSTING", "Memanggil ClipTok._press('post') sekali.")
			elseif now - video.since >= config.resultTimeout then
				self:block("ClipTok tidak mencapai ready/posted. Salin laporan; tidak mengeklik UI acak.")
			else
				self:status("POST_CUT", "Menunggu video ready/posted dari UI game.")
			end
			return
		end
		if self.video then
			self:block("Video ditutup tanpa transisi Next yang teramati. Pastikan sesi kosong lalu OFF > Rescan."); return
		end

		local session = self.session
		if session and session.doneIssued then
			-- A counter change alone cannot close the outcome: native ClipTok is
			-- required by this profile. Do not skip a slow Finish/product flow.
			if now - (session.resultWaitAt or session.doneAt) >= config.resultTimeout then
				self:block("Done tidak menghasilkan ClipTok/progres yang dikenali. Mungkin tertahan dialog Finish/produk; Salin Laporan Auto Cut.")
			elseif snapshot.videoKnown == false then
				self:status("WAIT_VIDEO", "Solver/Done sudah diserahkan; pembaca video belum siap. " .. tostring(snapshot.videoReason or "Lihat hasil di game; tidak mengulang Done."))
			else
				self:status("VERIFYING", "Menunggu hasil game. Jika dialog Finish/produk terbuka, selesaikan lewat UI; tidak memalsukan produk/rating.")
			end
			return
		end
		if session and not snapshot.active then
			self:block("Sesi CutStation ditutup sebelum Done. Tidak menerapkan solver ke pelanggan pengganti."); return
		end
		if snapshot.active then
			if snapshot.uiReady == false then
				self.uiWaitAt = self.uiWaitAt or now
				if now - self.uiWaitAt >= config.resultTimeout then self:block("CutStation aktif tetapi ui() belum tersedia. Salin Laporan Auto Cut.")
				else self:status("WAIT_UI", "CutStation aktif; menunggu UI game selesai dibuat sebelum solver/Done.") end
				return
			end
			self.uiWaitAt = nil
			if not session then
				self.cutSerial = self.cutSerial + 1
				session = { id = self.cutSerial, since = now, baselineCuts = snapshot.cuts, doneButton = snapshot.doneButton }
				self.session = session
				self.metrics.started = self.metrics.started + 1
			end
			if not session.solveIssued and now - session.since < config.solverSettleSeconds then
				self:status("WAIT_SOLVER", "CutStation aktif; menunggu 0.25 detik agar model rambut client siap sebelum solver.")
			elseif not session.solveIssued then
				session.solveIssued = true
				self:begin("SOLVE", ports.solve(snapshot))
				self:status("SOLVING", "Menjalankan CutStation.autoPerfect() pada sesi client aktif.")
			elseif session.solved and now - session.since >= config.minCutSeconds and now - session.solvedAt >= 0.15 then
				if snapshot.doneReady == false or snapshot.doneDispatchReady == false then
					session.doneWaitAt = session.doneWaitAt or now
					if now - session.doneWaitAt >= config.resultTimeout then
						self:block((snapshot.doneReason or "Tombol Done asli belum siap/format berubah.") .. " Batas tunggu 25 detik; salin Laporan Auto Cut.")
					else self:status("WAIT_DONE", snapshot.doneReason or "Solver dipanggil; menunggu CutStation.ui().done.Face terlihat dan aktif.") end
					return
				end
				session.doneIssued, session.doneAt = true, now -- latch before dispatch, even on an exception
				self:begin("DONE", ports.finish(snapshot))
				self:status("SUBMITTING", "Memanggil tombol Done asli sekali; game menghitung hasilnya.")
			else
				self:status("CUTTING", "Solver sudah dipanggil; menunggu minimum 2.8 detik sejak sesi teramati.")
			end
		else
			self.uiWaitAt = nil
			self:nextCustomer(snapshot)
		end
	end

	function self:step()
		if not self.alive or self.busy then return end
		self.busy = true
		local ok, err = xpcall(function()
			-- Even OFF/dead cannot leave a hanging native operation indefinitely.
			if self.request then
				local job = self.request
				local at = job.completedAt or ports.now()
				if (job.done and at - self.requestAt >= config.operationTimeout)
					or (not job.done and ports.now() - self.requestAt >= config.operationTimeout) then
					self:block(tostring(self.requestKind) .. " timeout; tidak mengulang aksi yang hasilnya belum pasti.")
				end
			end
			if self.phase ~= "BLOCKED" and (not self.enabled or self.pausePending) then
				local resumeReady = self:observePaused()
				if not self.enabled or not resumeReady then return end
			end
			if self.enabled and self.phase ~= "BLOCKED" then self:advance() end
		end, function(value) return tostring(value) end)
		self.busy = false
		if not ok then self:block("Native controller error: " .. tostring(err)) end
	end
	return self
end
-- END TESTABLE CORE

-- BEGIN TESTABLE MANUAL
-- Read-only guidance. These parsers are conservative adapters, not an evidenced
-- game order schema. Never derive a guard from a hairstyle or real-world mm.
local ManualGuide = {
	regionNames = { top = "Atas", left = "Sisi kiri", right = "Sisi kanan", sides = "Kedua sisi",
		back = "Belakang", front = "Depan", hairline = "Garis rambut", beard = "Janggut", all = "Seluruh rambut" },
	regionAliases = {
		{ "hairline", { "hairline", "lineup", "line up", "garis rambut", "outline" } },
		{ "left", { "left", "kiri" } }, { "right", { "right", "kanan" } },
		{ "top", { "top", "crown", "atas" } }, { "back", { "back", "nape", "belakang", "tengkuk" } },
		{ "front", { "front", "fringe", "depan", "poni" } }, { "beard", { "beard", "janggut" } },
		{ "sides", { "sides", "samping", "kedua sisi" } }, { "all", { "all hair", "whole head", "seluruh rambut" } }
	},
	toolAliases = {
		{ "Clippers", { "clippers", "clipper" } }, { "Scissors", { "scissors", "scissor", "gunting" } },
		{ "Razor", { "razor", "pisau cukur" } }, { "Trimmer", { "trimmer", "trimmers" } }, { "Sponge", { "sponge", "spons" } }
	}
}

function ManualGuide.regions(text)
	local found, seen = {}, {}
	for _, entry in ipairs(ManualGuide.regionAliases) do
		for _, alias in ipairs(entry[2]) do
			if Policy.phrase(text, alias) then seen[entry[1]] = true; break end
		end
	end
	if seen.left or seen.right then seen.sides = nil end
	for _, entry in ipairs(ManualGuide.regionAliases) do if seen[entry[1]] then table.insert(found, entry[1]) end end
	return found
end

function ManualGuide.tool(text)
	local found
	for _, entry in ipairs(ManualGuide.toolAliases) do
		for _, alias in ipairs(entry[2]) do
			if Policy.phrase(text, alias) then
				if found and found ~= entry[1] then return nil, "Lebih dari satu alat pada instruksi yang sama." end
				found = entry[1]; break
			end
		end
	end
	return found
end

function ManualGuide.guard(value)
	local number = value
	if type(value) == "string" then
		local raw = value:match("^%s*#?%s*(.-)%s*$")
		if not raw or not raw:match("^%d*%.?%d+$") then return nil end
		number = tonumber(raw)
	end
	if not Policy.finite(number) or number < 0 or number > 32 then return nil end
	return number
end

function ManualGuide.parseText(text, regionHint, source)
	local rows, clauses = {}, {}
	if type(text) ~= "string" then return rows end
	text = text:sub(1, 2400):gsub("<[Bb][Rr]%s*/?>", "\n"):gsub("<[^>]->", "")
		:gsub("[|;]", "\n"):gsub(",%s+", "\n"):gsub("%.%s+", "\n")
	-- Unscoped continuations (e.g. "top scissors, do not cut") must not silently
	-- lose the restriction. Separate explicit regions remain separate clauses.
	for line in text:gmatch("[^\n\r]+") do
		if #ManualGuide.regions(line) == 0 and #clauses > 0 then clauses[#clauses] = clauses[#clauses] .. " " .. line
		else table.insert(clauses, line) end
	end
	for _, line in ipairs(clauses) do
		local regions = ManualGuide.regions(line)
		if #regions == 0 and ManualGuide.regionNames[regionHint] then regions = { regionHint } end
		if #regions > 0 then
			local tool, conflict = ManualGuide.tool(line)
			local guard, lower = nil, line:lower()
			local function accept(value, position)
				local rest = lower:sub(position)
				local after = rest:match("^%s*(.*)$")
				local number = ManualGuide.guard((value:gsub("%.$", "")))
				if number == nil or rest:match("^[%a%d%.%%]") or rest:match("^,%d") then
					conflict = "Nomor guard tidak valid/bersatuan; tidak dikonversi dari mm."; return
				end
				if after:match("^[-/+%%]") or after:match("^%d") or after:match("^–") or after:match("^—")
					or after:match("^to%s") or after:match("^through%s") or after:match("^thru%s")
					or after:match("^or%s") or after:match("^and%s+%d")
					or after:match("^atau%s") or after:match("^sampai%s") then
					conflict = "Guard berupa rentang/pilihan; perlu batas zona yang jelas."
				end
				for _, unit in ipairs({ "mm", "cm", "inch", "inches", "stud", "studs" }) do
					if Policy.phrase(after:match("^(%S+)") or "", unit) then conflict = "Panjang bersatuan bukan nomor guard; tidak dikonversi." end
				end
				if guard ~= nil and guard ~= number then conflict = "Ada beberapa guard; jangan pilih salah satu secara acak." end
				guard = number
			end
			for value, position in lower:gmatch("#%s*([+-]?%d+%.?%d*)()") do accept(value, position) end
			for value, position in lower:gmatch("guard%s*[:=#]?%s*([+-]?%d+%.?%d*)()") do accept(value, position) end
			if guard ~= nil and not Policy.phrase(line, "guard") then
				for _, word in ipairs({ "style", "hairstyle", "haircut", "product", "design", "dye", "color", "customer", "tier", "level" }) do
					if Policy.phrase(line, word) then conflict = "Nomor style/produk/tier bukan nomor guard yang terbukti." end
				end
			end
			if #regions > 1 then
				local prefix, instruction = line:match("^(.-):%s*(.*)$")
				if not prefix or #ManualGuide.regions(prefix) ~= #regions or #ManualGuide.regions(instruction) > 0 then
					conflict = "Beberapa area dalam kalimat ambigu; perlu instruksi terpisah atau daftar area sebelum titik dua."
				end
			end
			if not tool and guard ~= nil then tool = "Clippers" end
			local keep = Policy.phrase(line, "do not cut") or Policy.phrase(line, "don't cut")
				or Policy.phrase(line, "jangan potong") or Policy.phrase(line, "leave untouched")
				or Policy.phrase(line, "keep unchanged") or (Policy.phrase(line, "keep") and Policy.phrase(line, "long"))
			if not keep and (Policy.phrase(line, "not") or Policy.phrase(line, "no") or Policy.phrase(line, "never")
				or Policy.phrase(line, "without") or Policy.phrase(line, "don't") or Policy.phrase(line, "jangan")
				or Policy.phrase(line, "except") or Policy.phrase(line, "avoid")) then
				conflict = "Ada larangan/pengecualian; tidak diubah menjadi perintah memotong."
			end
			if guard ~= nil and (Policy.phrase(line, "fade") or Policy.phrase(line, "blend") or Policy.phrase(line, "gradient")
				or Policy.phrase(line, "least") or Policy.phrase(line, "most")) then
				conflict = "Fade/batas panjang perlu guard per zona; satu angka belum cukup."
			end
			if keep and #regions > 1 and (tool or guard ~= nil) then conflict = "Instruksi potong/pertahankan beberapa area belum terpisah." end
			for _, region in ipairs(regions) do
				table.insert(rows, { region = region, tool = tool, guard = guard, keep = keep, conflict = conflict,
					source = source or "Teks order", text = line:sub(1, 200) })
			end
		end
	end
	return rows
end

function ManualGuide.describe(step)
	local area = ManualGuide.regionNames[step.region] or "Area belum diketahui"
	if step.state == "KEEP" then return area .. ": JANGAN DIPOTONG (sesuai order)." end
	if step.state == "DONE" then return area .. ": strand ini sudah sesuai target; jangan potong strand ini lagi." end
	if step.state == "OVERCUT" then return area .. ": STOP, strand ini lebih pendek dari target; tidak bisa dipanjangkan kembali." end
	if step.state == "CONFLICT" then return area .. ": KONFLIK — " .. tostring(step.conflict) end
	local tool = step.tool or "Alat belum terbaca"
	local guard = step.tool == "Clippers" and (step.guard ~= nil and " | Guard #" .. tostring(step.guard) or " | Guard ? — jangan potong dulu") or ""
	return area .. ": " .. tool .. guard .. (step.measured and string.format(" | panjang %.4g > target %.4g (satuan game)", step.currentLength, step.targetLength) or " | teks order saja; target presisi belum terbaca")
end

function ManualGuide.covers(a, b)
	return a == b or (a == "all" and b ~= "beard") or (a == "sides" and (b == "left" or b == "right"))
end

function ManualGuide.overlaps(a, b)
	if a == b then return true end
	if a == "all" or b == "all" then return a ~= "beard" and b ~= "beard" end
	return (a == "sides" and (b == "left" or b == "right")) or (b == "sides" and (a == "left" or a == "right"))
end

function ManualGuide.plan(snapshot)
	local plan = { state = "WAIT_CUSTOMER", detail = "Siap. Layani pelanggan manual; panduan muncul saat CutHUD dibuka.", steps = {}, snapshot = snapshot }
	if not snapshot.alive then plan.state, plan.detail = "WAIT_CHARACTER", "Menunggu karakter hidup; penanda lama dibersihkan."; return plan end
	if not snapshot.hudOpen then return plan end
	if snapshot.staleHud then plan.state, plan.detail = "WAIT_NEW_SESSION", "Karakter berganti. Tutup/selesaikan HUD lama sebelum membaca pelanggan berikutnya."; return plan end
	local candidates, general, hasParts = {}, {}, {}
	for index, row in ipairs(snapshot.rows or {}) do
		if index > 256 then break end
		if ManualGuide.regionNames[row.region] then
			local step = table.clone(row)
			local tool, toolError = ManualGuide.tool(step.tool or "")
			step.tool, step.guard = tool, ManualGuide.guard(step.guard)
			step.conflict = step.conflict or toolError
			if row.tool ~= nil and not tool then step.conflict = step.conflict or "Alat eksplisit belum dikenali/ambigu." end
			if row.guard ~= nil and step.guard == nil then step.conflict = "Guard bukan angka valid." end
			if step.guard ~= nil and tool and tool ~= "Clippers" then step.conflict = "Guard terpasang pada alat non-Clippers; cek order." end
			if not tool and step.guard ~= nil then step.tool = "Clippers" end
			for _, key in ipairs({ "currentLength", "targetLength" }) do
				if row[key] ~= nil and (not Policy.finite(row[key]) or row[key] < 0) then step.conflict = "Data panjang tidak valid." end
			end
			table.insert(candidates, step)
			if step.part then hasParts[step.region] = true else table.insert(general, step) end
		end
	end
	local function reconcile(a, b)
		if (a.tool and b.tool and a.tool ~= b.tool) or (a.guard ~= nil and b.guard ~= nil and a.guard ~= b.guard)
			or (a.keep == true and (b.tool or b.guard ~= nil) and not b.keep)
			or (b.keep == true and (a.tool or a.guard ~= nil) and not a.keep) then
			a.conflict, b.conflict = "Data order untuk area yang sama tidak konsisten.", "Data order untuk area yang sama tidak konsisten."
		end
	end
	for index, a in ipairs(candidates) do
		for nextIndex = index + 1, #candidates do
			local b = candidates[nextIndex]
			if ManualGuide.overlaps(a.region, b.region) and (not a.part or not b.part or a.part == b.part) then reconcile(a, b) end
		end
	end
	for _, step in ipairs(candidates) do
		for _, row in ipairs(general) do
			if ManualGuide.covers(row.region, step.region) then
				step.conflict = step.conflict or row.conflict
				step.tool, step.guard = step.tool or row.tool, step.guard ~= nil and step.guard or row.guard
				step.keep = step.keep or row.keep
			end
		end
	end
	local pending, unknown, conflicts, overcut = 0, 0, 0, 0
	for _, step in ipairs(candidates) do
		if step.part or not hasParts[step.region] then
			step.measured = step.part ~= nil and step.tool ~= "Sponge" and Policy.finite(step.currentLength)
				and Policy.finite(step.targetLength) and step.currentLength >= 0 and step.targetLength >= 0
			local tolerance = Policy.finite(step.tolerance) and math.clamp(step.tolerance, 0, 0.1) or 0.0001
			if step.conflict then step.state = "CONFLICT"
			elseif step.measured and step.currentLength < step.targetLength - tolerance then step.state = "OVERCUT"
			elseif step.keep then step.state = "KEEP"
			elseif step.measured and math.abs(step.currentLength - step.targetLength) <= tolerance then step.state = "DONE"
			elseif not step.tool or (step.tool == "Clippers" and step.guard == nil) then step.state = "UNKNOWN"
			else step.state = "NEEDED" end
			local duplicate = false
			for _, other in ipairs(plan.steps) do
				if other.region == step.region and other.part == step.part and other.tool == step.tool
					and other.guard == step.guard and other.state == step.state then duplicate = true; break end
			end
			if not duplicate then
				table.insert(plan.steps, step)
				if step.state == "NEEDED" then pending = pending + 1
				elseif step.state == "UNKNOWN" then unknown = unknown + 1
				elseif step.state == "CONFLICT" then conflicts = conflicts + 1
				elseif step.state == "OVERCUT" then overcut = overcut + 1 end
			end
		end
	end
	if #plan.steps == 0 then
		plan.state, plan.detail = "UNSUPPORTED", "Order/guard belum terbaca. Nama/gambar hairstyle saja tidak cukup; tidak menebak nomor guard."
	elseif conflicts > 0 or overcut > 0 then
		plan.state, plan.detail = "CAUTION", "Ada konflik/area terlalu pendek. Jangan ikuti area peringatan sebagai perintah memotong."
	elseif unknown > 0 or not snapshot.head then
		plan.state, plan.detail = "PARTIAL", unknown > 0 and "Sebagian alat/guard belum terbaca; area bertanda ? jangan dipotong dulu."
			or "Instruksi terbaca, tetapi kepala pelanggan belum terikat dengan pasti; tanpa penanda dunia."
	elseif pending == 0 then
		plan.state, plan.detail = "READABLE_AREAS_DONE", "Area yang datanya terbaca sudah sesuai/harus dipertahankan. Bukan jaminan seluruh haircut selesai."
	else
		plan.state, plan.detail = "GUIDING", "Part strand numerik terikat. Penanda menunjuk part, BUKAN garis/bidang potong presisi."
	end
	local measured = 0
	for _, step in ipairs(plan.steps) do if step.measured then measured = measured + 1 end end
	plan.measuredCount = measured
	if measured == 0 and (plan.state == "GUIDING" or plan.state == "READABLE_AREAS_DONE") then
		plan.state, plan.detail = "TARGET_UNAVAILABLE", "Target per-strand belum terbaca. Instruksi teks boleh dibaca, tetapi tidak menggambar lokasi perkiraan."
	end
	return plan
end

-- GUI viewport cameras may have unusable ViewportSize. Project with the actual
-- GUI rectangle and vertical FOV; markers are siblings, not viewport children.
function ManualGuide.project(x, y, z, fov, width, height)
	if not Policy.finite(x) or not Policy.finite(y) or not Policy.finite(z) or not Policy.finite(fov)
		or not Policy.finite(width) or not Policy.finite(height) then return nil end
	if z >= -0.05 or fov <= 0 or fov >= 179 or width <= 0 or height <= 0 then return nil end
	local halfHeight = -z * math.tan(math.rad(fov) / 2)
	local px = width * 0.5 + x / (2 * halfHeight * width / height) * width
	local py = height * 0.5 - y / (2 * halfHeight) * height
	if px < 0 or px > width or py < 0 or py > height then return nil end
	return px, py
end

local function newManualGuideController(ports)
	local self = { enabled = false, alive = true, busy = false, nextAt = 0, character = nil, blockedHud = nil,
		plan = { state = "OFF", detail = "Nyalakan Manual Guide sebelum melayani pelanggan.", steps = {} } }
	function self:setEnabled(value)
		local desired = value == true
		if not self.alive or self.enabled == desired then return end
		self.enabled, self.nextAt = desired, 0
		self.plan = { state = desired and "WAIT_CUSTOMER" or "OFF", detail = desired
			and "Siap. Layani pelanggan manual; menunggu CutHUD." or "Panduan dimatikan; semua penanda dibersihkan.", steps = {} }
		if not desired then pcall(ports.clear) end
	end
	function self:step()
		if not self.alive or not self.enabled or self.busy or ports.now() < self.nextAt then return end
		self.busy, self.nextAt = true, ports.now() + 0.25
		local ok, err = pcall(function()
			local waiting = ports.waiting and ports.waiting()
			if waiting then
				ports.clear()
				self.plan = { state = "WAIT_AUTO_OPERATION", detail = waiting, steps = {} }
				return
			end
			local snapshot = ports.read()
			if snapshot.hudOpen and (not snapshot.alive or (self.character and snapshot.character ~= self.character)) then self.blockedHud = snapshot.hud end
			if not snapshot.hudOpen or snapshot.hud ~= self.blockedHud then self.blockedHud = nil end
			self.character = snapshot.character
			snapshot.staleHud = self.blockedHud ~= nil
			local plan = ManualGuide.plan(snapshot)
			if self.alive and self.enabled then self.plan = plan; ports.show(plan) end
		end)
		self.busy = false
		if not ok then
			pcall(ports.clear)
			self.plan = { state = "ERROR", detail = "Panduan gagal membaca data: " .. tostring(err), steps = {} }
		end
	end
	function self:destroy()
		if not self.alive then return end
		self.enabled, self.alive = false, false
		pcall(ports.clear)
	end
	return self
end
-- END TESTABLE MANUAL

local VERSION = "3.3.1"
local PLACE_ID = 129516203408961
if game.PlaceId ~= PLACE_ID then
	warn("[BarberEmpire] Game salah; tidak memasang UI, koneksi, atau mengirim remote. PlaceId=" .. tostring(game.PlaceId))
	return nil
end

local environment = getfenv()
local function global(name)
	local value = environment[name]
	if value ~= nil then return value end
	if type(environment.getgenv) == "function" then
		local ok, env = pcall(environment.getgenv)
		if ok and type(env) == "table" then return env[name] end
	end
	return nil
end
local singleton = global("shared")
if type(singleton) ~= "table" then
	local getGlobalEnvironment = global("getgenv")
	local ok, env = false, nil
	if type(getGlobalEnvironment) == "function" then ok, env = pcall(getGlobalEnvironment) end
	singleton = ok and type(env) == "table" and env or environment
end
local previousScript = singleton.BarberEmpire
local previousController = type(previousScript) == "table" and type(previousScript.version) == "string"
	and previousScript.version:match("^3%.") and previousScript.controller or nil
local interruptedPrevious = type(previousController) == "table"
	and (previousController.session ~= nil or previousController.request ~= nil or previousController.video ~= nil or previousController.nextIssued == true or previousController.phase == "BLOCKED")

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UIS = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")
local HttpService = game:GetService("HttpService")
local VirtualUser = game:GetService("VirtualUser")
local player = Players.LocalPlayer
if not player then warn("[BarberEmpire] Jalankan dari client setelah LocalPlayer siap."); return nil end
if type(previousScript) == "table" and type(previousScript.detach) == "function" then
	local ok, err = pcall(previousScript.detach)
	if not ok then warn("[BarberEmpire] Cleanup versi lama gagal: " .. tostring(err)) end
end

local BarberEmpire = {
	version = VERSION, enabled = true, autoCut = false, manualGuide = false, autoSweep = false, autoRestock = false,
	autoCollect = false, autoPostVideo = false, autoUpgradeChair = false, autoUpgradeStations = false,
	autoBuildShop = false, autoSkillTree = false, autoToolTiers = false,
	autoHireBarbers = false, autoHireSweepers = false, autoClaimRewards = false,
	reserveCash = 0, antiAfk = true, infiniteJump = false, noclip = false, walkSpeed = nil
}
singleton.BarberEmpire = BarberEmpire
local connections, jobs, prompts, drops, heads = {}, {}, {}, {}, {}
local routes = {}
local controller, rayfield, fallbackGui, statusElement, autoToggle, nativeClient
local visible
local manualController, manualToggle, manualStatusElement, setManualGuide
local syncingManualToggle = false
local uiRoots, buttonCache, buttonCacheAt = {}, {}, -math.huge
local originalCollisions = setmetatable({}, { __mode = "k" })
local originalSpeeds = setmetatable({}, { __mode = "k" })
local notes = {}
local heartbeatCount, heartbeatAt, workerFault = 0, nil, nil
local lastUiAt, lastAuxAt, auxCursor = 0, 0, 0
local auxiliaryReason, focused = "", true
local cashNames = { "Cash", "Money", "Coins" }
local clientNames = { "Clients", "Haircuts", "CustomersServed", "Cuts" }

local function note(message)
	message = tostring(message)
	if notes[#notes] == message then return end
	table.insert(notes, message)
	if #notes > 30 then table.remove(notes, 1) end
	warn("[BarberEmpire] " .. message)
end

local function connect(signal, callback)
	local connection = signal:Connect(callback)
	table.insert(connections, connection)
	return connection
end

local function attribute(object, name)
	local ok, value = pcall(function() return object:GetAttribute(name) end)
	if ok then return value end
	return nil
end

local function localParts()
	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	local root = character and character:FindFirstChild("HumanoidRootPart")
	return character, humanoid, root
end

local function readNumber(names)
	local stats = player:FindFirstChild("leaderstats")
	for _, name in ipairs(names) do
		local value = attribute(player, name)
		if Policy.finite(value) then return value end
		local object = stats and stats:FindFirstChild(name)
		if object and (object:IsA("NumberValue") or object:IsA("IntValue")) and Policy.finite(object.Value) then return object.Value end
	end
	return nil
end

local function hudOpen()
	-- Once bound, the game's own active flag is authoritative. An Enabled
	-- ScreenGui can be a permanently-mounted, invisible shell.
	if nativeClient and nativeClient.cut then
		local ok, active = pcall(nativeClient.isActive)
		if ok and type(active) == "boolean" then return active end
	end
	local gui = player:FindFirstChildOfClass("PlayerGui")
	local hud = gui and gui:FindFirstChild("CutHUD")
	if not hud or not visible(hud) then return false end
	if hud:IsA("GuiObject") then return hud.AbsoluteSize.X > 0 and hud.AbsoluteSize.Y > 0 end
	-- Unbound fallback is conservative (UI presence, not session proof). Only
	-- inspect direct visible containers here: Manual already scans its bounded
	-- layout at 4Hz, and drawing/camera movement must not rescan it every frame.
	for _, object in ipairs(hud:GetChildren()) do
		if object:IsA("GuiObject") and visible(object) and object.AbsoluteSize.X > 0 and object.AbsoluteSize.Y > 0 then return true end
	end
	return false
end

local function snapshot()
	local character, humanoid, root = localParts()
	return {
		character = character, alive = humanoid ~= nil and humanoid.Health > 0 and root ~= nil,
		hudOpen = hudOpen(), cash = readNumber(cashNames), clients = readNumber(clientNames)
	}
end

local function shape(value, depth)
	depth = depth or 0
	if type(value) ~= "table" or depth >= 2 then return typeof(value) end
	local keys, count = {}, 0
	for key, child in pairs(value) do
		count = count + 1
		if count > 14 then table.insert(keys, "..."); break end
		table.insert(keys, (type(key) == "string" and key:sub(1, 48) or "[" .. typeof(key) .. "]") .. ":" .. shape(child, depth + 1))
	end
	table.sort(keys)
	return "{" .. table.concat(keys, ", ") .. "}"
end

local function startJob(label, callback)
	local job = { done = false, ok = false, cancelled = false, at = os.clock(), label = label }
	jobs[job] = true
	function job.cancel()
		if job.release then pcall(job.release) end
		job.cancelled = true
		jobs[job] = nil
		if job.thread and coroutine.status(job.thread) ~= "dead" then pcall(task.cancel, job.thread) end
	end
	job.thread = task.spawn(function()
		local ok, result = pcall(callback, job)
		if job.release then
			local released, releaseError = job.release()
			if not released and ok then ok, result = false, "Input release gagal: " .. tostring(releaseError) end
		end
		if job.cancelled or not BarberEmpire.enabled then return end
		job.ok, job.done, job.completedAt = ok, true, os.clock()
		if ok then job.value = result else job.error = tostring(result) end
		jobs[job] = nil
	end)
	return job
end

local function bindAuxiliaryProtocol()
	local lab = RS:FindFirstChild("HairLab")
	local root = lab and lab:FindFirstChild("Remotes")
	local tip = root and root:FindFirstChild("TipJar")
	routes.TipJar = tip and tip:IsA("RemoteFunction") and tip or nil
end

-- GUI policy: respect every ancestor, not merely Button.Visible. Never scan CoreGui.
visible = function(object)
	if not object or not object.Parent then return false end
	local current = object
	while current and current ~= game do
		if uiRoots[current] then return false end
		if current:IsA("GuiObject") and not current.Visible then return false end
		if current:IsA("ScreenGui") and not current.Enabled then return false end
		if current:IsA("CanvasGroup") and current.GroupTransparency >= 1 then return false end
		current = current.Parent
	end
	local screen = object:FindFirstAncestorOfClass("ScreenGui")
	if screen and Policy.phrase(screen.Name, "rayfield") then return false end
	return true
end

local function buttonText(button)
	local text = button:IsA("TextButton") and button.Text or ""
	if text == "" then
		for _, child in ipairs(button:GetDescendants()) do
			if child:IsA("TextLabel") and visible(child) then text = text .. " " .. child.Text end
		end
	end
	return Policy.normalize(text ~= "" and text or button.Name)
end

local function buttons()
	if os.clock() - buttonCacheAt < 0.5 then return buttonCache end
	buttonCache, buttonCacheAt = {}, os.clock()
	local gui = player:FindFirstChildOfClass("PlayerGui")
	if gui then
		for _, object in ipairs(gui:GetDescendants()) do
			if object:IsA("GuiButton") then table.insert(buttonCache, object) end
		end
	end
	return buttonCache
end

local function canUseButton(button)
	local gui = player:FindFirstChildOfClass("PlayerGui")
	if not gui or not button:IsDescendantOf(gui) then return false end
	if not visible(button) or not button.Active or button.AbsoluteSize.X <= 0 or button.AbsoluteSize.Y <= 0 then return false end
	local ok, interactable = pcall(function() return button.Interactable end)
	return not ok or interactable ~= false
end

local function activateButton(button)
	local fireSignal = global("firesignal")
	if not canUseButton(button) then return false end
	if type(fireSignal) ~= "function" then
		auxiliaryReason = "firesignal tidak tersedia; interaksi GUI dilewati (tanpa klik mouse buta)."
		return false
	end
	-- One event only. Firing both Click and Activated can submit/buy twice.
	local ok, err = pcall(fireSignal, button.Activated)
	if not ok then note("GUI activation: " .. tostring(err)) end
	return ok -- means dispatched, not server-confirmed
end

local function tryPostVideo()
	if not BarberEmpire.enabled or (not BarberEmpire.autoCut and not BarberEmpire.autoPostVideo) then return false end
	for _, button in ipairs(buttons()) do
		if canUseButton(button) then
			local screen = button:FindFirstAncestorOfClass("ScreenGui")
			local name = screen and Policy.normalize(screen.Name) or ""
			local text = buttonText(button)
			if (name == "cuthud" or name:find("cliptok", 1, true) or name:find("result", 1, true))
				and (text == "post video" or text == "post to cliptok" or text == "upload video" or text == "post") then
				return activateButton(button)
			end
		end
	end
	return false
end

local tipJob, tipQuarantined, lastTipAt = nil, false, -math.huge
local function collectTips()
	if not BarberEmpire.enabled or (not BarberEmpire.autoCut and not BarberEmpire.autoCollect) then return end
	if tipQuarantined or os.clock() - lastTipAt < 4 then return end
	if tipJob and not tipJob.done then return end
	if not routes.TipJar then bindAuxiliaryProtocol() end
	local tip = routes.TipJar
	if not tip or not tip:IsDescendantOf(RS) then return end
	lastTipAt = os.clock()
	tipJob = startJob("TipJar", function() return tip:InvokeServer("collect") end)
end

local function indexObject(object)
	if object:IsA("BasePart") and object.Name == "Head" then heads[object] = true end
	if object:IsA("ProximityPrompt") then prompts[object] = true end
	if object:IsA("BasePart") and object:FindFirstChildOfClass("TouchTransmitter") then drops[object] = true end
	if object:IsA("TouchTransmitter") and object.Parent and object.Parent:IsA("BasePart") then drops[object.Parent] = true end
end

local function worldPosition(object)
	local parent = object.Parent
	if not parent then return nil end
	if parent:IsA("Attachment") then return parent.WorldPosition end
	if parent:IsA("BasePart") then return parent.Position end
	if parent:IsA("Model") then return parent:GetPivot().Position end
	return nil
end

-- Return true (ours), false (someone else's), or nil (not known).
local function owned(object)
	local current = object
	while current and current ~= Workspace do
		for _, key in ipairs({ "OwnerUserId", "OwnerId", "UserId", "PlotOwnerId", "Owner" }) do
			local value = attribute(current, key)
			if value ~= nil and value ~= "" and value ~= 0 then
				return value == player.UserId or tostring(value) == tostring(player.UserId) or value == player.Name
			end
		end
		local owner = current:FindFirstChild("Owner")
		if owner and owner:IsA("ObjectValue") and owner.Value then return owner.Value == player or owner.Value == player.Character end
		current = current.Parent
	end
	return nil
end

local function costOf(object)
	-- A price belongs to this button/prompt or its immediate item, NOT the whole shop.
	local candidates = { object }
	local parent = object.Parent
	if parent and not parent:IsA("ScreenGui") then
		table.insert(candidates, parent)
		if parent:IsA("Attachment") and parent.Parent then table.insert(candidates, parent.Parent) end
	end
	-- Check ALL relevant currency declarations before accepting any numeric price.
	local cashCurrency = false
	for _, candidate in ipairs(candidates) do
		local currency = attribute(candidate, "Currency")
		if currency then
			if Policy.normalize(currency) ~= "cash" and Policy.normalize(currency) ~= "money" then return nil end
			cashCurrency = true
		end
	end
	for _, candidate in ipairs(candidates) do
		for _, key in ipairs({ "CashCost", "Cost", "Price" }) do
			local value = attribute(candidate, key)
			if (key == "CashCost" or cashCurrency) and Policy.finite(value) and value >= 0 then return value end
		end
		if candidate:IsA("TextButton") then
			local amount = Policy.cashAmount(candidate.Text)
			if amount then return amount end
		end
		for _, child in ipairs(candidate:GetChildren()) do
			if (child:IsA("TextLabel") or child:IsA("TextButton")) and visible(child) then
				local amount = Policy.cashAmount(child.Text)
				if amount then return amount end
			end
		end
	end
	return nil
end

local dangerWords = { "robux", "gamepass", "game pass", "premium", "rebirth", "reset", "sell", "reroll", "retrain" }
local function safeAction(text)
	for _, word in ipairs(dangerWords) do if Policy.phrase(text, word) then return false end end
	return not tostring(text):lower():find("r$", 1, true)
end

-- Ancillary actions use explicit verbs+nouns and at most ONE nearby owned prompt.
-- Unknown remote signatures/prices/ownership are skipped, never guessed.
local actions = {
	{ flag = "autoSweep", verbs = { "sweep", "clean" }, nouns = { "floor", "hair" } },
	{ flag = "autoRestock", verbs = { "restock", "refill" }, nouns = { "product", "supply", "stock" }, spend = true },
	{ flag = "autoUpgradeChair", verbs = { "upgrade" }, nouns = { "chair" }, spend = true },
	{ flag = "autoUpgradeStations", verbs = { "upgrade" }, nouns = { "station" }, spend = true },
	{ flag = "autoBuildShop", verbs = { "build", "buy" }, nouns = { "decoration", "shop piece", "section" }, spend = true },
	{ flag = "autoSkillTree", verbs = { "unlock", "buy", "upgrade" }, nouns = { "skill", "node" }, spend = true },
	{ flag = "autoToolTiers", verbs = { "buy", "upgrade", "equip" }, nouns = { "clippers", "trimmer", "scissors", "razor", "sponge" }, spend = true },
	{ flag = "autoHireBarbers", verbs = { "hire" }, nouns = { "barber" }, spend = true },
	{ flag = "autoHireSweepers", verbs = { "hire" }, nouns = { "sweeper" }, spend = true },
	{ flag = "autoClaimRewards", verbs = { "claim", "collect" }, nouns = { "reward", "daily", "gift", "playtime", "safe" } }
}

local function anyPhrase(text, phrases)
	for _, phrase in ipairs(phrases) do if Policy.phrase(text, phrase) then return true end end
	return false
end

local function tryAuxiliary(action)
	if not BarberEmpire.enabled then return false end
	local _, humanoid, root = localParts()
	if not root or not humanoid or humanoid.Health <= 0 then return false end
	local firePrompt = global("fireproximityprompt")
	if type(firePrompt) ~= "function" then auxiliaryReason = "fireproximityprompt tidak tersedia."; return false end
	local best, bestDistance
	for prompt in pairs(prompts) do
		if prompt.Parent and prompt.Enabled and owned(prompt) == true then
			local text = prompt.ActionText .. " " .. prompt.ObjectText
			if safeAction(text) and anyPhrase(text, action.verbs) and anyPhrase(text, action.nouns) then
				local position = worldPosition(prompt)
				local distance = position and (position - root.Position).Magnitude
				if distance and distance <= prompt.MaxActivationDistance and (not bestDistance or distance < bestDistance) then
					if not action.spend or Policy.canSpend(costOf(prompt), readNumber(cashNames), BarberEmpire.reserveCash) then
						best, bestDistance = prompt, distance
					else
						auxiliaryReason = "Belanja dilewati: harga/cash tidak jelas atau melanggar Reserve Cash."
					end
				end
			end
		end
	end
	if best then
		local ok, err = pcall(firePrompt, best)
		if not ok then note("Prompt: " .. tostring(err)) end
		return ok
	end
	return false
end

local function collectNearbyDrops()
	if not BarberEmpire.enabled then return end
	local touch = global("firetouchinterest")
	local _, humanoid, root = localParts()
	if type(touch) ~= "function" or not root or not humanoid or humanoid.Health <= 0 then return end
	for part in pairs(drops) do
		if part.Parent and owned(part) == true and (part.Position - root.Position).Magnitude <= 10 then
			local folder = part.Parent
			if folder and (folder.Name == "MyCoins" or folder.Name == "CashDrops") then
				pcall(touch, root, part, 0)
				pcall(touch, root, part, 1)
				break
			end
		end
	end
end

local function restoreCollisions()
	for part, original in pairs(originalCollisions) do
		if part.Parent then pcall(function() part.CanCollide = original end) end
		originalCollisions[part] = nil
	end
end

local function restoreSpeeds()
	for humanoid, values in pairs(originalSpeeds) do
		if humanoid.Parent and humanoid.WalkSpeed == values.applied then
			pcall(function() humanoid.WalkSpeed = values.original end)
		end
		originalSpeeds[humanoid] = nil
	end
end

local function updateMovement()
	local character, humanoid = localParts()
	if not character or not humanoid then return end
	local speed = BarberEmpire.walkSpeed
	if Policy.finite(speed) then
		if not originalSpeeds[humanoid] then originalSpeeds[humanoid] = { original = humanoid.WalkSpeed } end
		if humanoid.WalkSpeed ~= speed then humanoid.WalkSpeed = speed end
		originalSpeeds[humanoid].applied = speed
	end
	if BarberEmpire.noclip then
		for _, part in ipairs(character:GetDescendants()) do
			if part:IsA("BasePart") then
				if originalCollisions[part] == nil then originalCollisions[part] = part.CanCollide end
				part.CanCollide = false
			end
		end
	elseif next(originalCollisions) then
		restoreCollisions()
	end
end


-- Manual mode reads the active CutHUD only. Unknown schemas remain UNKNOWN.
-- This adapter never calls a game remote, clicks a button, or equips a tool.
local guideRuntime = { gui = nil, panel = nil, body = nil, labels = {}, highlights = {}, items = {}, lastRead = {}, lastDraw = -math.huge }
local guideOrderNames = { order = true, request = true, instructions = true, ["customer request"] = true,
	["haircut order"] = true, ["order details"] = true, ["style request"] = true, ["desired style"] = true,
	["order text"] = true, ["request text"] = true, ["customer order"] = true, ["order label"] = true }
local guideReferenceNames = { customer = true, ["active customer"] = true, ["customer model"] = true, client = true }
local function guideName(value)
	return Policy.normalize(tostring(value or ""):gsub("(%l)(%u)", "%1 %2"))
end

function guideRuntime.clearMarkers()
	for _, label in pairs(guideRuntime.labels) do pcall(function() label:Destroy() end) end
	for _, highlight in pairs(guideRuntime.highlights) do pcall(function() highlight:Destroy() end) end
	guideRuntime.labels, guideRuntime.highlights, guideRuntime.items = {}, {}, {}
end

function guideRuntime.clear()
	guideRuntime.clearMarkers()
	if guideRuntime.gui then
		uiRoots[guideRuntime.gui] = nil
		pcall(function() guideRuntime.gui:Destroy() end)
	end
	guideRuntime.gui, guideRuntime.panel, guideRuntime.body, guideRuntime.snapshot = nil, nil, nil, nil
	guideRuntime.lastDraw = -math.huge
end

local function guideHead(root)
	if not root or not root.Parent then return nil end
	local head
	if root:IsA("BasePart") then
		head = root.Name == "Head" and root or nil
	elseif root:IsA("Model") or root:IsA("WorldModel") or root:IsA("ViewportFrame") then
		local objects = root:GetDescendants()
		if #objects > 4000 then return nil end
		for _, object in ipairs(objects) do
			if object.Name == "Head" and object:IsA("BasePart") then
				if head then return nil end -- an entire plot/reference collection is not one customer
				head = object
			end
		end
	end
	if not head then return nil end
	local model = head:FindFirstAncestorOfClass("Model")
	if model == player.Character then return nil end
	local ok, otherPlayer = pcall(function() return Players:GetPlayerFromCharacter(model) end)
	if ok and otherPlayer then return nil end
	return head
end

local function guideTarget(hud, descendants)
	local candidates, seen, hasReference, invalidReference = {}, {}, false, false
	local function add(head, root, viewport, source)
		if head and not seen[head] then
			seen[head] = true
			table.insert(candidates, { head = head, root = root, viewport = viewport, source = source })
		end
	end
	for index, object in ipairs(descendants) do
		if index > 3000 then break end
		if object:IsA("ObjectValue") and guideReferenceNames[guideName(object.Name)] and visible(object) then
			hasReference = true
			local target = object.Value
			local head = target and guideHead(target)
			local view = head and head:FindFirstAncestorOfClass("ViewportFrame")
			if head and owned(target) ~= false and (head:IsDescendantOf(Workspace) or (view and view:IsDescendantOf(hud) and visible(view))) then
				add(head, target:IsA("BasePart") and target.Parent or target, view, "Referensi pelanggan di CutHUD")
			else invalidReference = true end
		end
	end
	if invalidReference then return nil, "Referensi CutHUD belum valid/ownership berbeda; tidak memilih pengganti." end
	if #candidates > 1 then return nil, "Beberapa referensi pelanggan; tidak memilih NPC terdekat." end
	if #candidates == 1 then return candidates[1] end
	if hasReference then return nil, "Menunggu referensi pelanggan CutHUD." end
	local invalidView = false
	for index, object in ipairs(descendants) do
		if index > 3000 then break end
		if object:IsA("ViewportFrame") and visible(object) then
			local name = guideName(object.Name)
			local reference = Policy.phrase(name, "reference") or Policy.phrase(name, "target") or Policy.phrase(name, "order")
				or Policy.phrase(name, "request") or Policy.phrase(name, "preview")
			local current = attribute(object, "IsCustomerView") == true or Policy.phrase(name, "customer")
				or Policy.phrase(name, "current") or Policy.phrase(name, "client") or name == "cut viewport" or name == "hair viewport"
			if current and not reference then
				local head = guideHead(object)
				if head then add(head, head.Parent, object, "Viewport pelanggan (bukan model referensi)") else invalidView = true end
			end
		end
	end
	if invalidView then return nil, "Viewport pelanggan belum siap/berisi beberapa kepala; tidak mencari NPC pengganti." end
	if #candidates > 1 then return nil, "Beberapa viewport pelanggan; binding area ambigu." end
	if #candidates == 1 then return candidates[1] end
	for head in pairs(heads) do
		if head.Parent then
			local model = head:FindFirstAncestorOfClass("Model")
			local humanoid = model and model:FindFirstChildOfClass("Humanoid")
			local state = model and attribute(model, "State")
			local customer = model and (attribute(model, "IsCustomer") == true or Policy.phrase(guideName(model.Name), "customer") or Policy.phrase(guideName(model.Name), "client"))
			if customer and humanoid and humanoid.Health > 0 and owned(model) == true
				and (humanoid.SeatPart or state == "inChair" or state == "cutting") and guideHead(model) then
				add(head, model, nil, "Satu pelanggan duduk yang ownership-nya jelas")
			end
		end
	end
	if #candidates == 1 then return candidates[1] end
	return nil, #candidates > 1 and "Lebih dari satu pelanggan milikmu; perlu referensi CutHUD." or "Kepala pelanggan belum terikat; instruksi teks saja."
end

local function guideDeclaration(object, keys, normalize)
	local found, comparison, conflict
	for _, key in ipairs(keys) do
		local value = attribute(object, key)
		if value ~= nil then
			local canonical = normalize and normalize(value) or value
			if found ~= nil and canonical ~= comparison then conflict = "Deklarasi " .. keys[1] .. " saling berbeda." end
			found, comparison = value, canonical
		end
	end
	return found, conflict
end

local function guideAttributeRows(object, hint, orderContext, part)
	local toolKeys, guardKeys = { "RequiredTool", "TargetTool" }, { "RequiredGuard", "TargetGuard" }
	if orderContext then table.insert(toolKeys, "Tool"); table.insert(guardKeys, "Guard") end
	local tool, toolError = guideDeclaration(object, toolKeys, ManualGuide.tool)
	local guard, guardError = guideDeclaration(object, guardKeys, ManualGuide.guard)
	local targetLength, lengthError = guideDeclaration(object, { "TargetLength", "DesiredLength" })
	local currentLength = attribute(object, "CurrentLength")
	local keep = attribute(object, "DoNotCut") == true or attribute(object, "KeepLength") == true
	local region, regionError = guideDeclaration(object, { "GuideRegion", "HairRegion", "Region" }, guideName)
	if tool == nil and guard == nil and targetLength == nil and currentLength == nil and not keep then return {} end
	local rows = {}
	for _, area in ipairs(ManualGuide.regions(region or hint)) do
		local units, targetUnits = attribute(object, "LengthUnit"), attribute(object, "TargetLengthUnit")
		table.insert(rows, { region = area, tool = tool, guard = guard, targetLength = targetLength, currentLength = currentLength,
			keep = keep, part = part, tolerance = attribute(object, "LengthTolerance"), source = part and "Atribut strand pelanggan" or "Atribut order CutHUD",
			conflict = toolError or guardError or lengthError or regionError or (units and targetUnits and units ~= targetUnits and "Satuan panjang target/current berbeda." or nil) })
	end
	return rows
end

function guideRuntime.read()
	local character, humanoid, root = localParts()
	local result = { alive = root ~= nil and humanoid ~= nil and humanoid.Health > 0, character = character, hudOpen = false, rows = {} }
	guideRuntime.lastRead = { orderRows = 0, target = "none", reason = "Menunggu CutHUD", scanned = 0 }
	local gui = player:FindFirstChildOfClass("PlayerGui")
	local hud = gui and gui:FindFirstChild("CutHUD")
	result.hudOpen, result.hud = hud ~= nil and visible(hud) and hudOpen(), hud
	if not result.alive or not result.hudOpen then return result end
	local descendants = hud:GetDescendants()
	local target, reason = guideTarget(hud, descendants)
	if target then result.head, result.targetRoot, result.viewport = target.head, target.root, target.viewport end
	guideRuntime.lastRead.target, guideRuntime.lastRead.reason = target and target.source or "none", reason or "Target terikat ke CutHUD/ownership"
	local function append(rows)
		for _, row in ipairs(rows) do if #result.rows < 256 then table.insert(result.rows, row) end end
	end
	local function orderContext(object)
		local current = object
		local found = false
		while current and current ~= hud do
			local name = guideName(current.Name)
			if current:IsA("GuiButton") or name == "tools" or name == "toolbar" or name == "guards"
				or name == "tool selector" or name == "guard selector" or name == "inventory" then return false end
			if guideOrderNames[name] then found = true end
			current = current.Parent
		end
		return found
	end
	for _, key in ipairs({ "OrderText", "RequestText" }) do append(ManualGuide.parseText(attribute(hud, key), nil, "Atribut teks CutHUD")) end
	append(guideAttributeRows(hud, nil, true, nil))
	local groups = {}
	for index, object in ipairs(descendants) do
		if index > 3000 then break end
		if object:IsA("GuiObject") and visible(object) and orderContext(object) then
			append(guideAttributeRows(object, guideName(object.Name), true, nil))
			if object:IsA("TextLabel") and object.TextTransparency < 1 and object.AbsoluteSize.X > 0 and object.AbsoluteSize.Y > 0 then
				local hint = ManualGuide.regions(guideName(object.Name))
				local parsed = ManualGuide.parseText(object.Text, #hint == 1 and hint[1] or nil, "Teks order CutHUD")
				local informative = false
				for _, row in ipairs(parsed) do if row.tool or row.guard ~= nil or row.keep or row.conflict then informative = true end end
				if informative then append(parsed)
				else
					local parent = object.Parent
					if parent then
						groups[parent] = groups[parent] or {}
						table.insert(groups[parent], tostring(object.Text):sub(1, 400))
					end
				end
			end
		end
	end
	for parent, texts in pairs(groups) do
		local regions = ManualGuide.regions(guideName(parent.Name))
		local joined = table.concat(texts, " ")
		local textRegions = ManualGuide.regions(joined)
		-- A row with several independent headings is not an area/tool mapping.
		if #regions == 1 or #textRegions == 1 then
			append(ManualGuide.parseText(joined, #regions == 1 and regions[1] or nil, "Baris order CutHUD"))
		end
	end
	if target and target.root then
		local parts = target.root:GetDescendants()
		for index, object in ipairs(parts) do
			if index > 1600 then break end
			if object:IsA("BasePart") then append(guideAttributeRows(object, guideName(object.Name), false, object)) end
		end
	end
	guideRuntime.lastRead.orderRows, guideRuntime.lastRead.scanned = #result.rows, math.min(#descendants, 3000)
	return result
end

function guideRuntime.text(plan, limit)
	local lines, seen, omitted = { plan.state .. " | " .. plan.detail }, {}, 0
	limit = limit or 6
	for _, step in ipairs(plan.steps or {}) do
		local line = ManualGuide.describe(step)
		if not seen[line] then
			seen[line] = true
			if #lines <= limit then table.insert(lines, line) else omitted = omitted + 1 end
		end
	end
	if omitted > 0 then table.insert(lines, "+" .. omitted .. " petunjuk lain di data order.") end
	return table.concat(lines, "\n")
end

local function guideColor(step)
	if step.state == "DONE" or step.state == "KEEP" then return Color3.fromRGB(80, 215, 130) end
	if step.state == "OVERCUT" or step.state == "CONFLICT" then return Color3.fromRGB(255, 80, 90) end
	if step.state == "UNKNOWN" then return Color3.fromRGB(255, 180, 55) end
	return ({ Clippers = Color3.fromRGB(65, 195, 255), Scissors = Color3.fromRGB(255, 220, 80),
		Razor = Color3.fromRGB(255, 110, 125), Trimmer = Color3.fromRGB(255, 160, 75), Sponge = Color3.fromRGB(185, 135, 255) })[step.tool]
		or Color3.fromRGB(255, 180, 55)
end

local function guideLabel(parent, name, size, position)
	local label = Instance.new("TextLabel")
	label.Name, label.Size, label.Position = name, size, position
	label.Active, label.Selectable, label.TextWrapped, label.RichText = false, false, true, false
	label.BackgroundColor3, label.BackgroundTransparency = Color3.fromRGB(23, 27, 37), 0.12
	label.TextColor3, label.TextSize, label.ZIndex = Color3.new(1, 1, 1), 12, 20
	label.Parent = parent
	return label
end

function guideRuntime.ensureGui()
	if guideRuntime.gui and guideRuntime.gui.Parent and guideRuntime.panel and guideRuntime.panel.Parent == guideRuntime.gui
		and guideRuntime.body and guideRuntime.body:IsDescendantOf(guideRuntime.gui) then return end
	guideRuntime.clear()
	local gui = Instance.new("ScreenGui")
	guideRuntime.gui, uiRoots[gui] = gui, true
	gui.Name, gui.ResetOnSpawn, gui.IgnoreGuiInset, gui.DisplayOrder = "BarberEmpireManualGuide", false, true, 100
	pcall(function() gui.ScreenInsets = Enum.ScreenInsets.None end)
	gui.Parent = player:FindFirstChildOfClass("PlayerGui")
	assert(gui.Parent, "PlayerGui belum tersedia untuk panduan")
	local panel = Instance.new("Frame")
	panel.Name, panel.Size, panel.Position = "GuideCard", UDim2.fromOffset(350, 230), UDim2.new(1, -362, 1, -242)
	panel.BackgroundColor3, panel.BackgroundTransparency, panel.Parent = Color3.fromRGB(23, 27, 37), 0.1, gui
	guideRuntime.panel = panel
	local title = guideLabel(panel, "Title", UDim2.new(1, -12, 0, 24), UDim2.fromOffset(6, 2))
	title.Text, title.BackgroundTransparency = "MANUAL GUIDE | lo yang memotong", 1
	local scroll = Instance.new("ScrollingFrame")
	scroll.Name, scroll.Size, scroll.Position = "Steps", UDim2.new(1, -12, 1, -68), UDim2.fromOffset(6, 27)
	scroll.BackgroundTransparency, scroll.BorderSizePixel, scroll.ScrollBarThickness = 1, 0, 4
	scroll.CanvasSize, scroll.AutomaticCanvasSize = UDim2.fromOffset(0, 0), Enum.AutomaticSize.Y
	scroll.Parent = panel
	local body = guideLabel(scroll, "Instructions", UDim2.new(1, -8, 0, 0), UDim2.fromOffset(0, 0))
	body.TextXAlignment, body.TextYAlignment, body.AutomaticSize = Enum.TextXAlignment.Left, Enum.TextYAlignment.Top, Enum.AutomaticSize.Y
	body.BackgroundTransparency, guideRuntime.body = 1, body
	local legend = guideLabel(panel, "Legend", UDim2.new(1, -12, 0, 37), UDim2.new(0, 6, 1, -39))
	legend.TextSize, legend.BackgroundTransparency = 10, 1
	legend.Text = "CYAN Clippers | KUNING Scissors | PINK Razor | ORANYE Trimmer | UNGU Sponge\nHIJAU pertahankan/target tercapai | MERAH stop/konflik\nTANPA data target strand = TANPA penanda posisi. Tidak ada offset kepala tebakan."
end

function guideRuntime.show(plan)
	guideRuntime.ensureGui()
	guideRuntime.body.Text = guideRuntime.text(plan, 24)
	guideRuntime.snapshot = plan.snapshot
	local wanted, labels = {}, {}
	guideRuntime.items = {}
	local frame = plan.snapshot
	for _, step in ipairs(plan.steps) do
		if frame and frame.head and step.measured then
			local group = step.region .. ":" .. (step.state == "CONFLICT" and "conflict" or tostring(step.tool) .. ":" .. tostring(step.guard)) .. ":" .. step.state
			-- One readable label per area/tool; numeric parts can share that label.
			if not labels[group] and #guideRuntime.items < 16 then
				labels[group], wanted[group] = true, true
				local label = guideRuntime.labels[group]
				if not label or label.Parent ~= guideRuntime.gui or not label:FindFirstChild("TargetDot") or not label:FindFirstChild("Leader") then
					if label then label:Destroy() end
					label = guideLabel(guideRuntime.gui, "StrandMarker", UDim2.fromOffset(145, 40), UDim2.fromOffset(0, 0))
					label.AnchorPoint, label.Visible = Vector2.new(0.5, 1), false
					-- The dot identifies the actual part centre, NOT a computed cut boundary.
					local line, dot = Instance.new("Frame"), Instance.new("Frame")
					line.Name, line.Size, line.Position, line.AnchorPoint = "Leader", UDim2.fromOffset(2, 8), UDim2.new(0.5, 0, 1, 0), Vector2.new(0.5, 0)
					dot.Name, dot.Size, dot.Position, dot.AnchorPoint = "TargetDot", UDim2.fromOffset(6, 6), UDim2.new(0.5, 0, 1, 8), Vector2.new(0.5, 0.5)
					line.Active, dot.Active, line.BorderSizePixel, dot.BorderSizePixel = false, false, 0, 0
					line.ZIndex, dot.ZIndex, line.Parent, dot.Parent = 21, 21, label, label
					guideRuntime.labels[group] = label
				end
				local tool = step.tool or "Alat ?"
				local advice = step.state == "KEEP" and "JANGAN DIPOTONG" or step.state == "DONE" and "STOP: target tercapai"
					or step.state == "OVERCUT" and "STOP: terlalu pendek" or step.state == "CONFLICT" and "STOP: data konflik"
					or step.state == "UNKNOWN" and ("STOP | " .. tool .. (step.tool == "Clippers" and " | guard ?" or ""))
					or tool .. (step.tool == "Clippers" and (step.guard ~= nil and " #" .. tostring(step.guard) or " | guard ?") or "")
				label.Text = "STRAND " .. ManualGuide.regionNames[step.region] .. "\n" .. advice
				label.BorderColor3, label.BorderSizePixel = guideColor(step), 2
				label:FindFirstChild("Leader").BackgroundColor3, label:FindFirstChild("TargetDot").BackgroundColor3 = guideColor(step), guideColor(step)
				table.insert(guideRuntime.items, { label = label, part = step.part, viewport = frame.viewport, root = frame.targetRoot })
			end
		end
	end
	for key, label in pairs(guideRuntime.labels) do if not wanted[key] then label:Destroy(); guideRuntime.labels[key] = nil end end
	-- Highlights identify declared numeric parts, not a reconstructed cutting boundary.
	local highlightWanted, count = {}, 0
	for _, step in ipairs(plan.steps) do
		local part = step.part
		if part and step.measured and step.state ~= "UNKNOWN" and part:IsDescendantOf(Workspace) and count < 24 then
			highlightWanted[part], count = true, count + 1
			local highlight = guideRuntime.highlights[part]
			if not highlight or highlight.Parent ~= guideRuntime.gui then
				if highlight then highlight:Destroy() end
				highlight = Instance.new("Highlight")
				highlight.Name, highlight.Adornee, highlight.Parent = "ManualStrand", part, guideRuntime.gui
				highlight.FillTransparency, highlight.OutlineTransparency = 0.55, 0
				highlight.DepthMode = Enum.HighlightDepthMode.Occluded
				guideRuntime.highlights[part] = highlight
			end
			highlight.FillColor, highlight.OutlineColor = guideColor(step), guideColor(step)
		end
	end
	for part, highlight in pairs(guideRuntime.highlights) do if not highlightWanted[part] then highlight:Destroy(); guideRuntime.highlights[part] = nil end end
	guideRuntime.draw()
end

function guideRuntime.draw()
	local gui = guideRuntime.gui
	if not gui or not gui.Parent then return end
	local frame = guideRuntime.snapshot
	local character, humanoid = localParts()
	local targetLive = not frame or not frame.head or (frame.viewport and frame.head:IsDescendantOf(frame.viewport)
		and visible(frame.viewport)) or (not frame.viewport and frame.head:IsDescendantOf(Workspace))
	if frame and (frame.character ~= character or not humanoid or humanoid.Health <= 0
		or not frame.hud or not visible(frame.hud) or not hudOpen() or not targetLive) then
		guideRuntime.clearMarkers()
		return
	end
	if os.clock() - guideRuntime.lastDraw < 1 / 30 then return end
	guideRuntime.lastDraw = os.clock()
	local origin, area = gui.AbsolutePosition, gui.AbsoluteSize
	if area and area.X > 0 and area.Y > 0 then
		local width, height = math.min(350, area.X - 24), math.min(230, area.Y * 0.48)
		guideRuntime.panel.Size, guideRuntime.panel.Position = UDim2.fromOffset(width, height), UDim2.fromOffset(area.X - width - 12, area.Y - height - 12)
	end
	for _, item in ipairs(guideRuntime.items) do
		local ok, x, y = pcall(function()
			local part = item.part
			if not part or not part.Parent or (item.root and part ~= item.root and not part:IsDescendantOf(item.root)) then return nil end
			local point = part.Position
			local camera = item.viewport and item.viewport.CurrentCamera or Workspace.CurrentCamera
			if not camera then return nil end
			if item.viewport then
				local view = item.viewport
				if not view.Parent or not visible(view) or not view.CurrentCamera or math.abs(view.AbsoluteRotation % 360) > 0.001 then return nil end
				local localPoint = view.CurrentCamera.CFrame:PointToObjectSpace(point)
				local px, py = ManualGuide.project(localPoint.X, localPoint.Y, localPoint.Z, view.CurrentCamera.FieldOfView, view.AbsoluteSize.X, view.AbsoluteSize.Y)
				if not px then return nil end
				local screenX, screenY = view.AbsolutePosition.X + px, view.AbsolutePosition.Y + py
				local ancestor = view.Parent
				while ancestor and ancestor ~= game do
					if ancestor:IsA("GuiObject") and ancestor.ClipsDescendants then
						local at, size = ancestor.AbsolutePosition, ancestor.AbsoluteSize
						if screenX < at.X or screenX > at.X + size.X or screenY < at.Y or screenY > at.Y + size.Y then return nil end
					end
					ancestor = ancestor.Parent
				end
				return screenX - origin.X, screenY - origin.Y
			end
			-- Screen points and AbsolutePosition share GUI-inset coordinates.
			local screen, onScreen = camera:WorldToScreenPoint(point)
			if not onScreen or screen.Z <= 0 then return nil end
			local params = RaycastParams.new()
			params.FilterType, params.FilterDescendantsInstances, params.IgnoreWater = Enum.RaycastFilterType.Exclude, { character }, true
			local hit = Workspace:Raycast(camera.CFrame.Position, point - camera.CFrame.Position, params)
			if hit and hit.Instance ~= item.part then return nil end
			return screen.X - origin.X, screen.Y - origin.Y
		end)
		item.label.Visible = ok and x ~= nil and y ~= nil
		if item.label.Visible then item.label.Position = UDim2.fromOffset(x, y - 8) end
	end
end

-- Read-only profiles: arimatea-alt/BarberEmpire@e94ecf9 and
-- exlumiaa/exlumiaa-hub@8625cafe. Community observations, not live verification.
-- Only CutStation is required to cut. Video/Finish/executor extras must not
-- prevent a valid active haircut from reaching the native solver.
nativeClient = { cut = nil, clip = nil, finishApi = nil, cutModule = nil, nextFunction = nil,
	optional = {}, report = { profile = "CutStation native / e94ecf9 + 8625cafe", state = "NOT_LOADED" } }

local function debugFunction(name)
	local dbg = global("debug")
	local fn = type(dbg) == "table" and dbg[name]
	if type(fn) ~= "function" then fn = global(name) end
	return type(fn) == "function" and fn or nil
end

local function allUpvalues(fn)
	local getter = debugFunction("getupvalues")
	if not getter then return nil end
	local ok, values = pcall(getter, fn)
	return ok and type(values) == "table" and values or nil
end

local function readUpvalue(fn, index)
	local getter = debugFunction("getupvalue")
	if getter then
		local result = table.pack(pcall(getter, fn, index))
		if result[1] then
			-- Executor value-only and Lua name,value conventions; retain false.
			local value = result[2]
			if result.n >= 3 and type(value) == "string" then value = result[3] end
			if value ~= nil then return value end
		end
	end
	local values = allUpvalues(fn)
	if values then return values[index] end
	return nil
end

local function clientFolder()
	local lab = RS:FindFirstChild("HairLab")
	return lab and lab:FindFirstChild("Client")
end

local function nativeModulesValid(requireVideo)
	local client = clientFolder()
	assert(client and client:FindFirstChild("CutStation") == nativeClient.cutModule,
		"CutStation dilepas/diganti; perlu Rescan")
	if requireVideo then
		local slot = nativeClient.optional.ClipTok
		assert(slot and nativeClient.clip ~= nil and slot.api == nativeClient.clip and client:FindFirstChild("ClipTok") == slot.module,
			"ClipTok dilepas/diganti; aksi video tidak dikirim")
	end
end

-- Optional requires have their own timeout/quarantine. A broken video module
-- cannot fail INIT or poison native haircut state. Replaced/missing modules can
-- be discovered later without re-solving/re-submitting an existing haircut.
local function pollOptional(name, slot)
	local job = slot.job
	if job then
		if (job.completedAt or os.clock()) - job.at >= 8 then
			job.cancel(); slot.job, slot.state = nil, "TIMEOUT"
		elseif job.done then
			slot.job = nil
			local api = job.ok and job.value
			nativeClient.report[name .. "Exports"] = job.ok and shape(api) or tostring(job.error)
			local valid = type(api) == "table" and (name == "ClipTok" and type(api.isOpen) == "function" and type(api.ui) == "function"
				or name == "Finish" and type(api.choose) == "function")
			if valid then slot.api, slot.state = api, "READY" else slot.state = job.ok and "API_MISMATCH" or "REQUIRE_ERROR" end
		end
	end
	nativeClient.report[name .. "State"] = slot.state
	return slot.api
end

local function optionalApi(name)
	local client = clientFolder()
	local module = client and client:FindFirstChild(name)
	if module and not module:IsA("ModuleScript") then module = nil end
	local slot = nativeClient.optional[name]
	if not slot or slot.module ~= module then
		if slot and slot.job then slot.job.cancel() end
		slot = { module = module, state = module and "DEFERRED" or "MISSING" }
		nativeClient.optional[name] = slot
	end
	if module and slot.state == "DEFERRED" and BarberEmpire.enabled and BarberEmpire.autoCut then
		slot.state = "LOADING"
		slot.job = startJob("Native optional " .. name, function() return require(module) end)
	end
	return pollOptional(name, slot)
end

function nativeClient.pollOptional()
	-- Maintain existing watchdogs while OFF/dead, without loading any new API.
	for name, slot in pairs(nativeClient.optional) do if slot.job then pollOptional(name, slot) end end
end

local function videoFault(reason)
	local slot = nativeClient.optional.ClipTok
	if slot then slot.api, slot.state = nil, "GETTER_ERROR" end
	nativeClient.clip, nativeClient.nextFunction = nil, nil
	nativeClient.report.ClipTokState, nativeClient.report.videoError = "GETTER_ERROR", tostring(reason)
end

local function optionalBindings()
	nativeClient.clip, nativeClient.finishApi = optionalApi("ClipTok"), optionalApi("Finish")
	local press = nativeClient.clip and nativeClient.clip._press
	local coordinator = type(press) == "function" and readUpvalue(press, 2)
	nativeClient.nextFunction = type(coordinator) == "table" and type(coordinator.nextCustomer) == "function" and coordinator.nextCustomer or nil
	nativeClient.report.nextBridge = nativeClient.nextFunction and "ClipTok coordinator.nextCustomer"
		or "unavailable; original Next button / nearby owned Call only"
end

local function inputServices()
	if not nativeClient.inputChecked then
		nativeClient.inputChecked = true
		local ok, service = pcall(function() return game:GetService("GuiService") end)
		if ok then nativeClient.guiService = service end
		ok, service = pcall(function()
			local manager = game:GetService("VirtualInputManager")
			if type(manager.SendKeyEvent) == "function" then return manager end
		end)
		if ok then nativeClient.keyInput = service end
	end
	return nativeClient.guiService, nativeClient.keyInput
end

local function inputState(button)
	if not focused then return true, "Window tidak fokus; tidak mengirim input atau Done.", false end
	if UIS:GetFocusedTextBox() then return true, "Chat/textbox sedang aktif; tutup sebelum Auto Cut dilanjutkan.", false end
	local gui, input = inputServices()
	local menuKnown, menuOpen, selectionKnown, selected
	if gui then
		menuKnown, menuOpen = pcall(function() return gui.MenuIsOpen end)
		menuKnown = menuKnown and type(menuOpen) == "boolean"
		local ok, object = pcall(function() return gui.SelectedObject end)
		if ok then selectionKnown, selected = true, object end
	end
	if menuKnown and menuOpen then return true, "Menu Roblox terbuka; Auto Cut menunggu menu ditutup.", false end
	local selectionSafe = selected == nil or selected == button or (button and selected:IsDescendantOf(button))
	return false, nil, input ~= nil and menuKnown == true and menuOpen == false and selectionKnown == true and selectionSafe == true
end

local function nativeDoneButton(ui)
	if type(ui) ~= "table" or typeof(ui.done) ~= "Instance" then return nil end
	local face = ui.done:FindFirstChild("Face")
	return face and face:IsA("GuiButton") and face or nil
end

function nativeClient.discover()
	local client = clientFolder()
	local cut = client and client:FindFirstChild("CutStation")
	if not cut or not cut:IsA("ModuleScript") then
		nativeClient.report.state = "MISSING_CUTSTATION"
		return nil, "Menunggu HairLab.Client.CutStation (ModuleScript)."
	end
	nativeClient.report.state = "LOADING_CUT"
	return startJob("Native INIT", function()
		local api = require(cut)
		nativeClient.report.cutExports = shape(api)
		assert(type(api) == "table" and type(api.isActive) == "function" and type(api.ui) == "function"
			and type(api.autoPerfect) == "function", "CutStation wajib menyediakan isActive/ui/autoPerfect; lihat exports pada laporan")
		nativeClient.cut, nativeClient.cutModule = api, cut
		optionalBindings()
		inputServices()
		nativeClient.report.state = "CUT_READY"
		return true
	end)
end

function nativeClient.isActive()
	if not nativeClient.cut then return nil end
	nativeModulesValid()
	local value = nativeClient.cut.isActive()
	assert(value == nil or type(value) == "boolean", "CutStation.isActive() bukan boolean/nil")
	return value == true
end

function nativeClient.snapshot(ready)
	local character, humanoid, root = localParts()
	local stats = player:FindFirstChild("leaderstats")
	local counter = stats and stats:FindFirstChild("Cuts")
	local cuts = counter and (counter:IsA("IntValue") or counter:IsA("NumberValue")) and counter.Value or nil
	local state = { character = character, alive = humanoid ~= nil and humanoid.Health > 0 and root ~= nil,
		doneBusy = nativeClient.doneWork ~= nil and nativeClient.doneWork.running == true,
		cuts = Policy.finite(cuts) and cuts or nil, active = false, videoOpen = false, videoReady = false, videoPosted = false, videoKnown = false }
	if ready then
		state.active = nativeClient.isActive()
		local ui = nativeClient.cut.ui()
		assert(ui == nil or type(ui) == "table", "CutStation.ui() bukan table/nil")
		state.uiReady, state.doneButton = ui ~= nil, nativeDoneButton(ui)
		state.doneReady = state.doneButton ~= nil and canUseButton(state.doneButton)
		state.inputBlocked, state.inputReason, state.returnSafe = inputState(state.doneButton)
		state.doneDispatchReady = type(global("getconnections")) == "function" or type(global("firesignal")) == "function" or state.returnSafe
		if not state.doneDispatchReady then
			state.doneReason = "Tidak ada route Done otomatis yang aman pada executor/konteks ini. Solver sudah dipanggil; tekan Done asli game sendiri (tanpa mengulang haircut)."
		end
		optionalBindings()
		if nativeClient.clip then
			local ok, open, videoUi = pcall(function() return nativeClient.clip.isOpen(), nativeClient.clip.ui() end)
			if not ok or (open ~= nil and type(open) ~= "boolean") or (videoUi ~= nil and type(videoUi) ~= "table") then
				videoFault(ok and "ClipTok getter schema berubah" or open)
			else
				state.videoKnown, state.videoOpen = true, open == true
				state.videoReady, state.videoPosted = videoUi ~= nil and videoUi.ready == true, videoUi ~= nil and videoUi.posted == true
				state.videoCanPost = type(nativeClient.clip._press) == "function"
				nativeClient.report.videoUiShape = shape(videoUi)
			end
		end
		if nativeClient.finishApi then
			local open = readUpvalue(nativeClient.finishApi.choose, 11)
			if type(open) == "boolean" then state.dialogOpen = open end
		end
		state.videoReason = "ClipTok=" .. tostring(nativeClient.report.ClipTokState) .. "; " .. tostring(nativeClient.report.videoError or "lihat laporan bila hasil belum terbaca")
		nativeClient.report.cutUiShape = shape(ui)
		nativeClient.report.doneOptions = { connections = type(global("getconnections")) == "function", signal = type(global("firesignal")) == "function",
			returnInput = nativeClient.keyInput ~= nil, returnContextSafe = state.returnSafe, dispatchReady = state.doneDispatchReady }
	end
	nativeClient.last = state
	nativeClient.report.observed = { active = state.active, uiReady = state.uiReady, doneReady = state.doneReady,
		videoKnown = state.videoKnown, videoOpen = state.videoOpen, videoReady = state.videoReady, videoPosted = state.videoPosted,
		dialogOpen = state.dialogOpen, inputBlocked = state.inputBlocked, doneDispatchReady = state.doneDispatchReady, doneBusy = state.doneBusy }
	return state
end

local function nativeAction(label, callback)
	return startJob(label, function(job)
		assert(BarberEmpire.enabled and BarberEmpire.autoCut and not BarberEmpire.manualGuide, "Aksi native dibatalkan / Auto Cut OFF")
		nativeModulesValid()
		nativeClient.report.lastAction = label
		return callback(job)
	end)
end

local function assertNativeCut(expected)
	local current = nativeClient.snapshot(true)
	assert(current.alive and current.character == expected.character and current.active and not current.videoOpen,
		"Karakter/sesi berubah sebelum aksi native")
	assert(not Policy.finite(expected.cuts) or current.cuts == expected.cuts, "Cuts berubah sebelum aksi native")
	assert(not expected.doneButton or expected.doneButton == current.doneButton, "UI haircut berubah sebelum aksi native")
	assert(not current.inputBlocked, current.inputReason or "Input sedang dipakai pemain")
	return current
end

local function doneCallbackProfile(fn)
	local info = debugFunction("getinfo")
	if info then
		local ok, data = pcall(info, fn)
		if ok and type(data) == "table" and Policy.finite(data.nups) then
			return data.nups == 2 and type(readUpvalue(fn, 1)) == "boolean" and type(readUpvalue(fn, 2)) == "function"
		end
	end
	-- UNC getupvalues is an indexed table. It can establish the same exact
	-- two-slot profile when debug.getinfo/getupvalue are absent on an executor.
	local values, count = allUpvalues(fn), 0
	if not values then return false end
	for key in pairs(values) do if key ~= 1 and key ~= 2 then return false end; count = count + 1 end
	return count == 2 and type(values[1]) == "boolean" and type(values[2]) == "function"
end

local function originalDoneCallback(button)
	local getter = global("getconnections")
	if type(getter) ~= "function" then return nil end
	local ok, entries = pcall(getter, button.Activated)
	if not ok or type(entries) ~= "table" then return nil end
	local candidates, seen = {}, {}
	for index, entry in ipairs(entries) do
		if index > 64 then return nil, "Daftar callback Done terlalu besar; tidak mengirim input alternatif." end
		local readable, fn, enabled = pcall(function() return entry.Function, entry.Enabled end)
		if readable and type(fn) == "function" and enabled ~= false and not seen[fn] and doneCallbackProfile(fn) then
			seen[fn] = true; table.insert(candidates, fn)
		end
	end
	if #candidates > 1 then return nil, "Callback Done asli ambigu; tidak menjalankan callback acak atau input lain." end
	return candidates[1]
end

local function installInputRelease(job, callback, valid)
	local released = false
	job.inputValid = valid
	job.release = function()
		if released then return true end
		released = true
		if nativeClient.inputJob == job then nativeClient.inputJob = nil end
		job.release, job.inputValid = nil, nil
		return pcall(callback)
	end
	nativeClient.inputJob = job
end

function nativeClient.releaseInput()
	local job = nativeClient.inputJob
	if job and job.release then
		local ok, err = job.release()
		if not ok then note("Input release gagal: " .. tostring(err)) end
	end
end

function nativeClient.checkInput()
	local job = nativeClient.inputJob
	if not job then return end
	local ok, keep = pcall(function()
		local _, humanoid, root = localParts()
		if not BarberEmpire.enabled or not BarberEmpire.autoCut or not humanoid or humanoid.Health <= 0 or not root then return false end
		if inputState() then return false end
		return not job.inputValid or job.inputValid() == true
	end)
	-- Only release input WE own; never cancel an already-running game handler.
	if not ok or not keep then nativeClient.releaseInput() end
end

local function gameOwnedDone(route, callback, button, expected)
	local work = { running = true, character = expected.character, button = button }
	local report = { busy = true, route = route, at = os.clock() }
	nativeClient.doneWork, nativeClient.report.doneWork = work, report
	task.spawn(function()
		local ok, err = pcall(callback)
		work.running, work.ok = false, ok
		report.busy, report.ok, report.completedAt = false, ok, os.clock()
		if not ok and BarberEmpire.enabled and controller then controller:block(route .. " gagal: " .. tostring(err)) end
	end)
end

local function dispatchDone(button, job, expected)
	assert(button and canUseButton(button), "Tombol Done asli belum terlihat/aktif")
	local callback, ambiguity = originalDoneCallback(button)
	assert(not ambiguity, ambiguity)
	if callback then
		nativeClient.report.doneRoute = "Original CutStation Done callback"
		-- Original game work may yield in Finish. Do not own/cancel that thread.
		gameOwnedDone("Callback Done asli", callback, button, expected)
		return true
	end
	local fire = global("firesignal")
	if type(fire) == "function" then
		nativeClient.report.doneRoute = "Original Done.Activated"
		-- Some executors run the signal's callback inline, and Done can wait in
		-- Finish. Its thread must not be owned by the cancellable dispatch job.
		gameOwnedDone("Done.Activated", function() fire(button.Activated) end, button, expected)
		return true
	end
	-- Independent public reference observes Return as the game's Done shortcut.
	-- Unlike that hub, NEVER send it globally/repeatedly or after another route
	-- was attempted. Native session + solved state + actual visible Done + no
	-- chat/Core menu/focus conflict are mandatory before this one press.
	local current = assertNativeCut(expected)
	assert(current.doneButton == button and current.returnSafe, "Tidak ada route Done yang aman. Tutup chat/menu, atau tekan Done game sendiri setelah solver.")
	local input = nativeClient.keyInput
	nativeClient.report.doneRoute = "Guarded native Return shortcut"
	installInputRelease(job, function() input:SendKeyEvent(false, Enum.KeyCode.Return, false, game) end,
		function() return player.Character == expected.character and canUseButton(button) end)
	input:SendKeyEvent(true, Enum.KeyCode.Return, false, game)
	task.wait(0.05)
	if job.release then
		local ok, err = job.release()
		assert(ok, "Return release gagal: " .. tostring(err))
	end
	return true
end

function nativeClient.solve(expected)
	return nativeAction("Native SOLVE", function()
		assertNativeCut(expected)
		return nativeClient.cut.autoPerfect()
	end)
end

function nativeClient.finish(expected)
	return nativeAction("Native DONE", function(job)
		local current = assertNativeCut(expected)
		assert(current.doneButton, "CutStation.ui().done.Face bukan GuiButton")
		return dispatchDone(current.doneButton, job, expected)
	end)
end

function nativeClient.post(expected)
	return nativeAction("Native POST", function()
		nativeModulesValid(true)
		local current = nativeClient.snapshot(true)
		assert(current.alive and current.character == expected.character and not current.inputBlocked, "Karakter/input berubah sebelum Post")
		assert(current.videoOpen and current.videoReady and not current.videoPosted and current.videoCanPost, "ClipTok belum ready/post API tidak tersedia")
		return nativeClient.clip._press("post")
	end)
end

local function callPrompt(prompt)
	if not prompt.Parent or not prompt:IsDescendantOf(Workspace) or not prompt.Enabled or owned(prompt) ~= true then return false end
	local words = guideName(prompt.ActionText .. " " .. prompt.ObjectText)
	if not Policy.phrase(guideName(prompt.ActionText), "call") then return false end
	local customers = Workspace:FindFirstChild("Customers") -- independent public source's actual container
	return Policy.phrase(words, "chair") or Policy.phrase(words, "customer") or Policy.phrase(words, "customers")
		or customers ~= nil and prompt:IsDescendantOf(customers)
end

function nativeClient.next(expected)
	for _, button in ipairs(buttons()) do
		local screen = button:FindFirstAncestorOfClass("ScreenGui")
		local name = screen and Policy.normalize(screen.Name) or ""
		if expected.videoOpen and expected.videoPosted and type(global("firesignal")) == "function" and canUseButton(button)
			and (name:find("cliptok", 1, true) or name:find("result", 1, true)) and buttonText(button) == "next customer" then
			nativeClient.report.nextRoute = "Original Next Customer button"
			return nativeAction("Native NEXT", function()
				local current = nativeClient.snapshot(true)
				assert(current.alive and current.character == expected.character and not current.active and not current.inputBlocked
					and current.dialogOpen ~= true and current.videoOpen and current.videoPosted, "State hasil belum aman untuk Next")
				global("firesignal")(button.Activated)
				return true
			end)
		end
	end
	if nativeClient.nextFunction and ((expected.videoOpen and expected.videoPosted and type(nativeClient.clip._closeResults) == "function")
		or (not expected.videoOpen and expected.videoKnown and expected.dialogOpen == false)) then
		nativeClient.report.nextRoute = "ClipTok coordinator.nextCustomer"
		return nativeAction("Native NEXT", function()
			nativeModulesValid(true)
			local current = nativeClient.snapshot(true)
			assert(current.alive and current.character == expected.character and not current.active and not current.inputBlocked
				and current.dialogOpen ~= true, "Karakter/input berubah / CutStation/Finish masih aktif sebelum Next")
			assert(current.videoOpen == expected.videoOpen and current.videoPosted == expected.videoPosted, "State video berubah sebelum Next")
			if current.videoOpen then nativeClient.clip._closeResults() end
			return nativeClient.nextFunction()
		end)
	end
	local _, humanoid, root = localParts()
	if not expected.videoOpen and root and humanoid and humanoid.Health > 0 then
		for prompt in pairs(prompts) do
			if callPrompt(prompt) then
				local position = worldPosition(prompt)
				local fire = global("fireproximityprompt")
				local nativeHold = type(prompt.InputHoldBegin) == "function" and type(prompt.InputHoldEnd) == "function"
					and Policy.finite(prompt.HoldDuration) and prompt.HoldDuration >= 0 and prompt.HoldDuration <= 6
				if position and (position - root.Position).Magnitude <= prompt.MaxActivationDistance and (type(fire) == "function" or nativeHold) then
					nativeClient.report.nextRoute = type(fire) == "function" and "Owned nearby Call prompt" or "Owned Call InputHoldBegin/End"
					return nativeAction("Native CALL", function(job)
						local current = nativeClient.snapshot(true)
						local at = worldPosition(prompt)
						local _, hum, currentRoot = localParts()
						assert(current.character == expected.character and current.alive and not current.active and not current.videoOpen
							and current.dialogOpen ~= true and not current.inputBlocked and callPrompt(prompt)
							and at and currentRoot and hum and (at - currentRoot.Position).Magnitude <= prompt.MaxActivationDistance, "Prompt Call/konteks berubah atau di luar jangkauan")
						if type(fire) == "function" then fire(prompt)
						else
							installInputRelease(job, function() prompt:InputHoldEnd() end, function()
								local _, _, liveRoot = localParts()
								local point = worldPosition(prompt)
								return player.Character == expected.character and callPrompt(prompt) and liveRoot and point
									and (point - liveRoot.Position).Magnitude <= prompt.MaxActivationDistance
							end)
							prompt:InputHoldBegin()
							task.wait(prompt.HoldDuration + 0.05)
							if job.release then local ok, err = job.release(); assert(ok, "Call release gagal: " .. tostring(err)) end
						end
						return true
					end)
				end
			end
		end
	end
	return nil, expected.videoOpen and "Next Customer asli belum tersedia; tekan Next game atau salin laporan."
		or "Dekati interaksi Call milikmu atau mulai satu pelanggan. CutStation aktif akan diproses; tidak mengirim NewCustomer mentah."
end

local function manualEvidence()
	local ok, data = pcall(guideRuntime.read)
	if not ok then return "Manual probe error=" .. tostring(data) end
	local lines = { "Manual schema probe (read-only; unknown attrs: NAMES/TYPES ONLY)",
		"Binding=" .. HttpService:JSONEncode(guideRuntime.lastRead) }
	for index, row in ipairs(data.rows or {}) do
		if index > 32 then table.insert(lines, "... rows limited"); break end
		table.insert(lines, "Row region=" .. tostring(row.region) .. " tool=" .. tostring(row.tool) .. " guard=" .. tostring(row.guard)
			.. " current=" .. tostring(row.currentLength) .. " target=" .. tostring(row.targetLength) .. " source=" .. tostring(row.source))
	end
	local function appendTree(root, title, limit, partsOnly)
		if not root then table.insert(lines, title .. "=unbound"); return end
		table.insert(lines, title .. " (max " .. limit .. " nodes):")
		local count = 0
		for _, object in ipairs(root:GetDescendants()) do
			if not partsOnly or object:IsA("BasePart") then
				count = count + 1
				if count > limit then table.insert(lines, "... nodes limited"); break end
				local attrs, n = {}, 0
				for key, value in pairs(object:GetAttributes()) do
					n = n + 1; if n > 16 then table.insert(attrs, "..."); break end
					table.insert(attrs, tostring(key):sub(1, 48) .. ":" .. typeof(value))
				end
				table.sort(attrs)
				table.insert(lines, object.ClassName .. " " .. object.Name:sub(1, 80) .. " attrs={" .. table.concat(attrs, ", ") .. "}")
			end
		end
	end
	if nativeClient.cut then
		local fn, getInfo = nativeClient.cut.autoPerfect, debugFunction("getinfo")
		local okInfo, info = false, nil
		if getInfo then okInfo, info = pcall(getInfo, fn) end
		local count = okInfo and type(info) == "table" and info.nups
		if Policy.finite(count) and count >= 0 then
			table.insert(lines, "autoPerfect captured-state schema (types only; not invoked):")
			for index = 1, math.min(24, count) do table.insert(lines, "  slot " .. index .. "=" .. shape(readUpvalue(fn, index))) end
		else
			local values = allUpvalues(fn)
			if values then
				table.insert(lines, "autoPerfect available slots 1-24 (sparse; types only; not invoked):")
				for index = 1, 24 do
					if values[index] ~= nil then table.insert(lines, "  slot " .. index .. "=" .. shape(values[index])) end
				end
			end
		end
	end
	appendTree(data.hud, "CutHUD layout", 60, false)
	appendTree(data.targetRoot, "Bound customer parts", 32, true)
	table.insert(lines, "No precise boundary is inferred from a part centre or two lengths. Live strand/target mapping still required.")
	return table.concat(lines, "\n")
end
BarberEmpire.getManualEvidence = manualEvidence

local function diagnostics()
	local metrics = controller and controller.metrics or {}
	local state = snapshot()
	local lines = {
		"BarberEmpire " .. VERSION, "PlaceId=" .. tostring(game.PlaceId),
		"Enabled=" .. tostring(BarberEmpire.enabled) .. " AutoCut=" .. tostring(BarberEmpire.autoCut) .. " ManualGuide=" .. tostring(BarberEmpire.manualGuide),
		"Manual=" .. (manualController and guideRuntime.text(manualController.plan) or "INIT"),
		"Manual adapter=" .. HttpService:JSONEncode(guideRuntime.lastRead),
		"State=" .. (controller and controller.phase or "INIT"), "Detail=" .. (controller and controller.detail or ""),
		"Alive=" .. tostring(state.alive) .. " CutHUD=" .. tostring(state.hudOpen),
		"Heartbeat=" .. heartbeatCount .. " LastTickAge=" .. (heartbeatAt and string.format("%.2fs", os.clock() - heartbeatAt) or "never")
			.. " WorkerFault=" .. tostring(workerFault),
		"Cash=" .. tostring(state.cash) .. " Clients=" .. tostring(state.clients) .. " Reserve=" .. tostring(BarberEmpire.reserveCash),
		"Engine=" .. (controller and controller.engine or "INIT"),
		"PauseReconcile=" .. tostring(controller and controller.pausePending) .. " OwnedDoneBusy=" .. tostring(nativeClient.doneWork and nativeClient.doneWork.running or false),
		"Native adapter=" .. HttpService:JSONEncode(nativeClient.report),
		"Metrics=" .. HttpService:JSONEncode(metrics), "Aux=" .. auxiliaryReason,
		"Capabilities (Done: matching callback, Activated, OR guarded Return; no score override):"
	}
	for _, name in ipairs({ "request", "http_request", "firesignal", "getconnections", "getupvalue", "getupvalues", "fireproximityprompt", "firetouchinterest", "setclipboard" }) do
		table.insert(lines, "  " .. name .. "=" .. type(global(name)))
	end
	local lab = RS:FindFirstChild("HairLab")
	local root = lab and lab:FindFirstChild("Remotes")
	for _, name in ipairs({ "NewCustomer", "CutStart", "PayCut", "TipJar" }) do
		local object = root and root:FindFirstChild(name)
		table.insert(lines, name .. "=" .. (object and object.ClassName or "missing"))
	end
	local client = lab and lab:FindFirstChild("Client")
	for _, name in ipairs({ "CutStation", "ClipTok", "Finish" }) do
		local object = client and client:FindFirstChild(name)
		table.insert(lines, "HairLab.Client." .. name .. "=" .. (object and object.ClassName or "missing"))
	end
	table.insert(lines, "Recent state transitions:")
	if controller then
		for _, item in ipairs(controller.history) do
			table.insert(lines, string.format("%.2f %s: %s", item.at, item.phase, item.detail))
		end
	end
	for _, message in ipairs(notes) do table.insert(lines, "Note: " .. message) end
	-- Captured only on an explicit report request; no upload or broad chat scan.
	table.insert(lines, manualEvidence())
	table.insert(lines, "No direct NewCustomer/CutStart/PayCut. Native solver invocation is NOT proof of a five-star rating.")
	return table.concat(lines, "\n")
end
BarberEmpire.getDiagnostics = diagnostics

local function copyDiagnostics()
	local text = diagnostics()
	local clipboard = global("setclipboard") or global("toclipboard")
	if type(clipboard) == "function" then
		local ok = pcall(clipboard, text)
		if ok then note("Laporan disalin. Periksa isi error dari game/dependensi sebelum membagikannya; script tidak mengambil chat/cookie."); return end
	end
	print(text)
	note("Clipboard tidak tersedia; Diagnostics dicetak ke output executor.")
end

local function setAutoCut(value)
	if not BarberEmpire.enabled then return end
	if value == true and setManualGuide then setManualGuide(false) end
	BarberEmpire.autoCut = value == true
	if not BarberEmpire.autoCut then nativeClient.releaseInput() end
	if controller then controller:setEnabled(BarberEmpire.autoCut) end
	note(BarberEmpire.autoCut and "Auto Cut ON: menunggu worker/native client; status ada di Main."
		or "Auto Cut OFF = pause; Manual boleh ON. Tidak mengirim aksi baru, tetapi handler game yang sudah terkirim tetap diselesaikan game.")
	if autoToggle and autoToggle.CurrentValue ~= BarberEmpire.autoCut then
		pcall(function() autoToggle:Set(BarberEmpire.autoCut) end)
	end
end
BarberEmpire.setAutoCut = setAutoCut

setManualGuide = function(value)
	if not BarberEmpire.enabled or syncingManualToggle then return false end
	local desired = value == true
	if desired and BarberEmpire.autoCut then setAutoCut(false) end
	manualController:setEnabled(desired)
	BarberEmpire.manualGuide = desired
	if manualToggle and manualToggle.CurrentValue ~= desired then
		syncingManualToggle = true
		pcall(function() manualToggle:Set(desired) end)
		syncingManualToggle = false
	end
	return desired == (value == true)
end
BarberEmpire.setManualGuide = setManualGuide

local function retryAfterManualSession()
	if BarberEmpire.autoCut then note("Matikan Auto Cut dahulu sebelum Rescan."); return end
	if hudOpen() then note("Selesaikan/tutup sesi CutHUD dahulu sebelum Rescan."); return end
	if nativeClient.cut then
		local ok, state = pcall(nativeClient.snapshot, true)
		if ok and (state.videoOpen or state.dialogOpen == true or state.doneBusy == true) then
			note("Selesaikan Finish/ClipTok/Next atau tunggu handler Done asli selesai sebelum Rescan; jangan memotong alur hasil yang masih berjalan."); return
		end
	end
	local ok, reason = controller:reset()
	if not ok then note(reason) else
		for _, slot in pairs(nativeClient.optional) do if slot.job then slot.job.cancel() end end
		nativeClient.cut, nativeClient.clip, nativeClient.finishApi, nativeClient.nextFunction = nil, nil, nil, nil
		nativeClient.cutModule, nativeClient.last, nativeClient.optional = nil, nil, {}
		nativeClient.report = { profile = "CutStation native / e94ecf9 + 8625cafe", state = "RESET" }
		note("Rescan siap. Nyalakan Auto Cut lagi setelah sesi di game benar-benar kosong.")
	end
end
BarberEmpire.retry = retryAfterManualSession

function BarberEmpire.detach()
	if not BarberEmpire.enabled then return end
	BarberEmpire.enabled, BarberEmpire.autoCut, BarberEmpire.manualGuide = false, false, false
	nativeClient.releaseInput()
	if controller then controller:destroy() end
	if manualController then manualController:destroy() end
	for job in pairs(jobs) do job.cancel() end
	for _, connection in ipairs(connections) do pcall(function() connection:Disconnect() end) end
	table.clear(connections)
	restoreCollisions()
	restoreSpeeds()
	if rayfield then pcall(function() rayfield:Destroy() end) end
	if fallbackGui then pcall(function() fallbackGui:Destroy() end) end
	if singleton.BarberEmpire == BarberEmpire then singleton.BarberEmpire = nil end
end

controller = newAutoCutController({
	now = os.clock, snapshot = function(ready) return nativeClient.snapshot(ready) end,
	discover = nativeClient.discover, solve = nativeClient.solve, finish = nativeClient.finish,
	next = nativeClient.next, post = nativeClient.post,
	changed = function(phase, detail) if phase == "BLOCKED" then note(detail) end end
})
controller:restoreMetrics(previousController)
local recoveredLegacyPause = type(previousScript) == "table" and previousScript.version == "3.3.0"
	and controller:restoreLegacyPause(previousController)
if interruptedPrevious and not recoveredLegacyPause then
	controller:block("Script dijalankan ulang saat sesi sebelumnya belum pasti. Selesaikan sesi di game, lalu OFF > Rescan.")
end
BarberEmpire.controller = controller
manualController = newManualGuideController({
	now = os.clock, read = guideRuntime.read, show = guideRuntime.show, clear = guideRuntime.clear,
	waiting = function()
		local job = controller.request
		if job and not job.done and controller.requestKind ~= "INIT" then
			return "Manual ON; menunggu operasi " .. tostring(controller.requestKind) .. " yang sudah dikirim selesai. Panduan mulai otomatis, tanpa toggle ulang."
		end
		if nativeClient.doneWork and nativeClient.doneWork.running then
			return "Manual ON; Done asli masih menyelesaikan Finish/hasil. Selesaikan dialog game; panduan aktif otomatis setelah handler selesai."
		end
	end
})
BarberEmpire.manualController = manualController

local function statusText()
	local stats = controller.metrics
	local phase = BarberEmpire.autoCut and controller.phase or "OFF (pause " .. controller.phase .. ")"
	return "Engine: CutStation native | " .. phase .. "\n" .. controller.detail .. string.format(
		"\nSesi: %d | Solver: %d | Done: %d | Hasil client: %d | Video posted: %d\nRating 5-star belum diverifikasi; bukan angka yang dikirim script.",
		stats.started, stats.solved, stats.submitted, stats.completed, stats.posted)
		.. "\nVideo: " .. tostring(nativeClient.report.ClipTokState or "belum diinisialisasi")
		.. " | Done: " .. tostring(nativeClient.report.doneRoute or "menunggu sesi")
end

local function fetchUiLibrary()
	local url = "https://sirius.menu/rayfield"
	local request = global("request")
	if type(request) ~= "function" then request = global("http_request") end
	local syn = global("syn")
	local http = global("http")
	if type(request) ~= "function" and type(syn) == "table" then request = syn.request end
	if type(request) ~= "function" and type(http) == "table" then request = http.request end
	local job = startJob("Rayfield HTTP", function()
		if type(request) == "function" then
			local ok, response = pcall(request, { Url = url, Method = "GET" })
			local code = ok and type(response) == "table" and tonumber(response.StatusCode) or nil
			if ok and type(response) == "table" and type(response.Body) == "string" and #response.Body > 0
				and response.Success ~= false and (response.StatusCode == nil or (code and code >= 200 and code < 300)) then
				return response.Body
			end
		end
		return game:HttpGet(url)
	end)
	local deadline = os.clock() + 10
	while not job.done and BarberEmpire.enabled and os.clock() < deadline do task.wait(0.05) end
	if not job.done then job.cancel(); error("Timeout mengunduh Rayfield") end
	assert(job.ok and type(job.value) == "string", "Rayfield HTTP gagal: " .. tostring(job.error))
	local loader = global("loadstring")
	assert(type(loader) == "function", "loadstring tidak tersedia")
	local chunk, err = loader(job.value)
	assert(chunk, "Rayfield gagal di-compile: " .. tostring(err))
	local library = chunk()
	assert(type(library) == "table" and type(library.CreateWindow) == "function", "Rayfield API berubah")
	return library
end

local function createRayfieldUI()
	rayfield = fetchUiLibrary()
	local window = rayfield:CreateWindow({
		Name = "Barber Empire", LoadingTitle = "Barber Empire", LoadingSubtitle = "by Byte | v" .. VERSION,
		ConfigurationSaving = { Enabled = false }, Discord = { Enabled = false }, KeySystem = false
	})
	local main = window:CreateTab("Main", 4483362458)
	main:CreateSection("Satu kontrol untuk seluruh sesi")
	autoToggle = main:CreateToggle({ Name = "Auto Cut", CurrentValue = false, Flag = "AutoCut", Callback = setAutoCut })
	statusElement = main:CreateParagraph({ Title = "Status Auto Cut", Content = statusText() })
	main:CreateButton({ Name = "Salin Laporan Auto Cut", Callback = copyDiagnostics })
	main:CreateParagraph({ Title = "Solver client asli, bukan kirim rating 5", Content =
		"CutStation.isActive > autoPerfect > Done asli > ClipTok > Next/Call. OFF bisa ON lagi tanpa Rescan normal. Manual ON mengambil alih baca-saja. Jika tertahan Finish/produk, selesaikan dialog game. Tidak ada pemalsuan score/produk." })

	local manual = window:CreateTab("Manual", 4483362458)
	manual:CreateSection("Panduan potong manual — satu toggle")
	manualToggle = manual:CreateToggle({ Name = "Manual Guide", CurrentValue = false, Flag = "ManualGuide", Callback = setManualGuide })
	manualStatusElement = manual:CreateParagraph({ Title = "Status Manual", Content = guideRuntime.text(manualController.plan) })
	manual:CreateParagraph({ Title = "Nyalakan SEBELUM melayani", Content =
		"ON sebelum melayani > buka CutHUD. Hanya part/target strand yang terbaca diberi penanda. Tanpa data target: TARGET_UNAVAILABLE, bukan lokasi tebakan. Manual boleh ON setelah Auto; operasi yang benar-benar masih berjalan ditunggu otomatis. Lo tetap equip dan potong sendiri." })
	manual:CreateParagraph({ Title = "Warna & batas panduan", Content =
		"Cyan: Clippers | Kuning: Scissors | Pink: Razor | Oranye: Trimmer | Ungu: Sponge. Hijau: pertahankan/sesuai target. Merah: stop/konflik. Guard ? berarti belum diketahui. Nama/gambar hairstyle saja tidak dipakai untuk mengarang guard." })

	local shop = window:CreateTab("Shop & Staff", 4483362458)
	shop:CreateParagraph({ Title = "Opsional; bukan syarat Auto Cut", Content =
		"Prompt harus dekat dan terbukti milikmu. Belanja hanya jika harga Cash terbaca dan saldo setelahnya >= Reserve. Schema yang belum dikenal dilewati." })
	for _, action in ipairs(actions) do
		local flag = action.flag
		local names = {
			autoSweep = "Auto Sweep Floor", autoRestock = "Auto Restock (Cash)", autoUpgradeChair = "Auto Upgrade Chair",
			autoUpgradeStations = "Auto Upgrade Stations", autoBuildShop = "Auto Build Shop", autoSkillTree = "Auto Skill Nodes",
			autoToolTiers = "Auto Tool Tiers", autoHireBarbers = "Auto Hire Barbers", autoHireSweepers = "Auto Hire Sweepers", autoClaimRewards = "Auto Claim Rewards"
		}
		shop:CreateToggle({ Name = names[flag], CurrentValue = false, Flag = flag, Callback = function(value) BarberEmpire[flag] = value == true end })
	end
	shop:CreateToggle({ Name = "Auto Collect (di luar sesi cut)", CurrentValue = false, Flag = "AutoCollect", Callback = function(value) BarberEmpire.autoCollect = value == true end })
	shop:CreateToggle({ Name = "Auto Post (di luar sesi cut)", CurrentValue = false, Flag = "AutoPost", Callback = function(value) BarberEmpire.autoPostVideo = value == true end })
	shop:CreateSlider({ Name = "Reserve Cash", Range = { 0, 100000 }, Increment = 100, CurrentValue = 0, Flag = "ReserveCash", Callback = function(value)
		if Policy.finite(value) then BarberEmpire.reserveCash = math.max(0, value) end
	end })

	local movement = window:CreateTab("Player", 4483362458)
	local _, humanoid = localParts()
	local initialSpeed = humanoid and humanoid.WalkSpeed or 16
	movement:CreateSlider({ Name = "Walk Speed", Range = { 0, 120 }, Increment = 1, CurrentValue = math.clamp(initialSpeed, 0, 120), Flag = "WalkSpeed", Callback = function(value)
		if Policy.finite(value) and (value ~= initialSpeed or BarberEmpire.walkSpeed ~= nil) then BarberEmpire.walkSpeed = math.clamp(value, 0, 120) end
	end })
	movement:CreateButton({ Name = "Restore Game Walk Speed", Callback = function() BarberEmpire.walkSpeed = nil; restoreSpeeds() end })
	movement:CreateToggle({ Name = "Infinite Jump", CurrentValue = false, Flag = "InfiniteJump", Callback = function(value) BarberEmpire.infiniteJump = value == true end })
	movement:CreateToggle({ Name = "Noclip", CurrentValue = false, Flag = "Noclip", Callback = function(value)
		BarberEmpire.noclip = value == true
		if not value then restoreCollisions() end
	end })
	movement:CreateToggle({ Name = "Anti AFK", CurrentValue = true, Flag = "AntiAFK", Callback = function(value) BarberEmpire.antiAfk = value == true end })
	movement:CreateButton({ Name = "Unload Script", Callback = BarberEmpire.detach })

	local debugTab = window:CreateTab("Debug", 4483362458)
	debugTab:CreateButton({ Name = "Copy Diagnostics", Callback = copyDiagnostics })
	debugTab:CreateButton({ Name = "Print Diagnostics", Callback = function() print(diagnostics()) end })
	debugTab:CreateButton({ Name = "Dump Manual Guide (read-only)", Callback = function() print(manualEvidence()) end })
	debugTab:CreateButton({ Name = "Rescan (setelah sesi manual selesai)", Callback = retryAfterManualSession })
	debugTab:CreateButton({ Name = "Dump Remotes (read-only)", Callback = function()
		for _, object in ipairs(RS:GetDescendants()) do
			if object:IsA("RemoteEvent") or object:IsA("RemoteFunction") then print(object.ClassName .. " | " .. object:GetFullName()) end
		end
	end })
	debugTab:CreateButton({ Name = "Dump GUI (read-only)", Callback = function()
		for _, button in ipairs(buttons()) do print(button:GetFullName(), "visible=" .. tostring(canUseButton(button)), buttonText(button)) end
	end })
	debugTab:CreateButton({ Name = "Dump Prompts (read-only)", Callback = function()
		for prompt in pairs(prompts) do print(prompt:GetFullName(), prompt.ActionText, prompt.ObjectText, "owned=" .. tostring(owned(prompt))) end
	end })
end

-- Rayfield/network unavailable? Both modes remain usable with native tabs.
local function createFallbackUI()
	local gui = Instance.new("ScreenGui")
	fallbackGui, uiRoots[gui] = gui, true
	gui.Name, gui.ResetOnSpawn = "BarberEmpireFallback", false
	gui.Parent = player:FindFirstChildOfClass("PlayerGui") or player:WaitForChild("PlayerGui", 5)
	assert(gui.Parent, "PlayerGui belum tersedia")
	local frame = Instance.new("Frame")
	frame.Size, frame.Position, frame.AnchorPoint = UDim2.new(0.92, 0, 0.85, 0), UDim2.new(0, 12, 0.5, 0), Vector2.new(0, 0.5)
	frame.BackgroundColor3, frame.Parent = Color3.fromRGB(24, 27, 36), gui
	local constraint = Instance.new("UISizeConstraint")
	constraint.MinSize, constraint.MaxSize, constraint.Parent = Vector2.new(260, 300), Vector2.new(360, 460), frame
	local function label(parent, text, y, height, button)
		local element = Instance.new(button and "TextButton" or "TextLabel")
		element.Name, element.Text, element.TextWrapped, element.TextSize = text, text, true, 13
		element.TextColor3, element.BackgroundColor3 = Color3.new(1, 1, 1), Color3.fromRGB(40, 45, 59)
		element.Size, element.Position, element.Parent = UDim2.new(1, -20, 0, height), UDim2.fromOffset(10, y), parent
		return element
	end
	label(frame, "Barber Empire v" .. VERSION .. " | UI cadangan", 8, 28)
	local autoTab, manualTab = label(frame, "Auto Cut", 44, 30, true), label(frame, "Manual", 44, 30, true)
	autoTab.Size, manualTab.Size = UDim2.new(0.5, -15, 0, 30), UDim2.new(0.5, -15, 0, 30)
	manualTab.Position = UDim2.new(0.5, 5, 0, 44)
	local function page(name)
		local pane = Instance.new("ScrollingFrame")
		pane.CanvasSize, pane.ScrollBarThickness, pane.BorderSizePixel = UDim2.fromOffset(0, 222), 3, 0
		pane.Name, pane.Size, pane.Position = name, UDim2.new(1, 0, 1, -200), UDim2.fromOffset(0, 82)
		pane.BackgroundTransparency, pane.Parent = 1, frame
		return pane
	end
	local autoPage, manualPage = page("AutoPage"), page("ManualPage")
	manualPage.Visible = false
	local function selectManual(value)
		autoPage.Visible, manualPage.Visible = not value, value
		autoTab.BackgroundColor3 = Color3.fromRGB(not value and 50 or 32, 55, 80)
		manualTab.BackgroundColor3 = Color3.fromRGB(value and 50 or 32, 55, 80)
	end
	connect(autoTab.Activated, function() selectManual(false) end)
	connect(manualTab.Activated, function() selectManual(true) end)
	local autoButton = label(autoPage, "Auto Cut: OFF", 0, 34, true)
	autoToggle = { CurrentValue = false, Set = function(self, value)
		self.CurrentValue, autoButton.Text = value, value and "Auto Cut: ON" or "Auto Cut: OFF"
	end }
	connect(autoButton.Activated, function() setAutoCut(not BarberEmpire.autoCut) end)
	-- Reasons/routes are longer than the old counter-only status. Keep them
	-- reachable on mobile instead of cutting the text off in a 110px label.
	autoPage.CanvasSize = UDim2.fromOffset(0, 320)
	local autoStatus = label(autoPage, statusText(), 42, 270)
	statusElement = { Set = function(_, data) autoStatus.Text = data.Content end }
	local manualButton = label(manualPage, "Manual Guide: OFF", 0, 34, true)
	manualToggle = { CurrentValue = false, Set = function(self, value)
		self.CurrentValue, manualButton.Text = value, value and "Manual Guide: ON" or "Manual Guide: OFF"
	end }
	connect(manualButton.Activated, function() setManualGuide(not BarberEmpire.manualGuide) end)
	local manualStatus = label(manualPage, guideRuntime.text(manualController.plan), 42, 110)
	manualStatusElement = { Set = function(_, data) manualStatus.Text = data.Content end }
	local help = label(manualPage, "ON sebelum melayani > buka CutHUD. Penanda hanya jika target strand terbaca. TARGET_UNAVAILABLE/guard ? = jangan ditebak.", 158, 58)
	help.TextSize = 11
	local copy = label(frame, "Copy Diagnostics", 0, 28, true)
	local rescan = label(frame, "Rescan (Auto Cut harus OFF)", 0, 28, true)
	local unload = label(frame, "Unload", 0, 28, true)
	copy.Position, rescan.Position, unload.Position = UDim2.new(0, 10, 1, -108), UDim2.new(0, 10, 1, -72), UDim2.new(0, 10, 1, -36)
	connect(copy.Activated, copyDiagnostics)
	connect(rescan.Activated, retryAfterManualSession)
	connect(unload.Activated, BarberEmpire.detach)
end

local function initialize()
	-- Subscribe before seeding so StreamingEnabled additions/removals stay indexed.
	connect(Workspace.DescendantAdded, indexObject)
	connect(Workspace.DescendantRemoving, function(object) prompts[object], drops[object], heads[object] = nil, nil, nil end)
	for _, object in ipairs(Workspace:GetDescendants()) do indexObject(object) end
	connect(UIS.WindowFocused, function() focused = true end)
	connect(UIS.WindowFocusReleased, function() focused = false; nativeClient.releaseInput() end)
	connect(UIS.JumpRequest, function()
		if not BarberEmpire.enabled or not BarberEmpire.infiniteJump or not focused or UIS:GetFocusedTextBox() then return end
		local _, humanoid = localParts()
		if humanoid and humanoid.Health > 0 then pcall(function() humanoid:ChangeState(Enum.HumanoidStateType.Jumping) end) end
	end)
	connect(player.Idled, function()
		if not BarberEmpire.enabled or not BarberEmpire.antiAfk or BarberEmpire.manualGuide then return end
		local ok, err = pcall(function() VirtualUser:CaptureController(); VirtualUser:ClickButton2(Vector2.new()) end)
		if not ok then note("Anti AFK tidak didukung: " .. tostring(err)) end
	end)
	local uiJob = startJob("Rayfield UI", createRayfieldUI)
	local uiDeadline = os.clock() + 20
	while not uiJob.done and BarberEmpire.enabled and os.clock() < uiDeadline do task.wait(0.05) end
	if not BarberEmpire.enabled then return end -- re-execution/unload while UI was loading
	if not uiJob.done or not uiJob.ok then
		local uiError = uiJob.error or "Timeout load/init Rayfield"
		for job in pairs(jobs) do if job.label:find("Rayfield", 1, true) then job.cancel() end end
		note("Rayfield gagal; memakai UI cadangan: " .. tostring(uiError))
		if rayfield then pcall(function() rayfield:Destroy() end); rayfield = nil end
		autoToggle, statusElement, manualToggle, manualStatusElement = nil, nil, nil, nil
		createFallbackUI()
	end

	local heartbeatBusy = false
	connect(RunService.Heartbeat, function()
		if not BarberEmpire.enabled or heartbeatBusy then return end
		heartbeatBusy = true
		local ok, err = xpcall(function()
			local now = os.clock()
			heartbeatCount, heartbeatAt = heartbeatCount + 1, now
			if BarberEmpire.manualGuide ~= manualController.enabled then setManualGuide(BarberEmpire.manualGuide) end
			if BarberEmpire.manualGuide and BarberEmpire.autoCut then setAutoCut(false) end
			nativeClient.pollOptional()
			nativeClient.checkInput()
			controller:setEnabled(BarberEmpire.autoCut)
			controller:step()
			-- Movement is optional. A movement API error must not silently stop
			-- native haircutting before the controller receives its first tick.
			local movementOk, movementError = pcall(updateMovement)
			if not movementOk then note("Movement dilewati: " .. tostring(movementError)) end
			manualController:step()
			guideRuntime.draw()
			if not BarberEmpire.enabled then return end
			-- Other tasks never race an in-progress cut or a paused unresolved session.
			local phase = controller.phase
			local idle = not BarberEmpire.manualGuide and not hudOpen() and not controller.session and not controller.request
				and (phase == "READY" or phase == "DISCOVER")
			if idle and now - lastAuxAt >= 1.5 then
				lastAuxAt = now
				if BarberEmpire.autoCollect then collectTips(); collectNearbyDrops() end
				if BarberEmpire.autoPostVideo then tryPostVideo() end
				for _ = 1, #actions do
					auxCursor = auxCursor % #actions + 1
					local action = actions[auxCursor]
					if BarberEmpire[action.flag] and tryAuxiliary(action) then break end
				end
			end
			if tipJob and not tipJob.done and now - tipJob.at >= 8 then
				tipJob.cancel(); tipJob = nil; tipQuarantined = true
				note("TipJar timeout; dinonaktifkan untuk sesi script ini agar request tidak menumpuk.")
			elseif tipJob and tipJob.done and not tipJob.ok and not tipQuarantined then
				tipQuarantined = true; note("TipJar gagal: " .. tostring(tipJob.error))
			end
			if statusElement and now - lastUiAt >= 0.4 then
				lastUiAt = now
				pcall(function() statusElement:Set({ Title = "Status Auto Cut", Content = statusText() }) end)
				if manualStatusElement then pcall(function() manualStatusElement:Set({ Title = "Status Manual", Content = guideRuntime.text(manualController.plan) }) end) end
			end
		end, function(value) return tostring(value) end)
		heartbeatBusy = false
		if not ok then
			workerFault = tostring(err)
			controller:block("Worker error: " .. workerFault .. ". Salin Laporan Auto Cut.")
			setAutoCut(false)
			note("Worker dihentikan karena error: " .. workerFault)
		end
	end)
	note("v" .. VERSION .. " siap. Auto Cut memakai CutStation native, bukan PayCut/token mentah. Jika tidak bergerak: Main > Salin Laporan Auto Cut.")
end

local ok, err = xpcall(initialize, function(value) return tostring(value) end)
if not ok then note("Initialize gagal: " .. tostring(err)); BarberEmpire.detach() end
return BarberEmpire
