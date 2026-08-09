-- Automatic start for the CP/M machine: press B at the MFAMON prompt so the
-- session opens straight at the A> prompt of CP/M.  The keyboard is yours
-- from then on.
--
--   MFA_SCREENDUMP  seconds after which to dump the terminal screen as a
--                   coarse map and exit - used to verify this file itself

MFA = {}
MFA.dump = tonumber(os.getenv("MFA_SCREENDUMP") or "0")
MFA.steps = { { time = 2.0, text = "B\r", done = false } }

for _, scr in pairs(manager.machine.screens) do MFA.screen = scr end

local function screendump()
	local s = MFA.screen
	if not s then print("no screen device") return end
	local w, h = s.width, s.height
	local px = s:pixels()
	local lit, cols, rows = 0, 80, 24
	local grid = {}
	for r = 1, rows do grid[r] = {} for c = 1, cols do grid[r][c] = 0 end end
	for y = 0, h - 1 do
		for x = 0, w - 1 do
			local i = (y * w + x) * 4
			if (px:byte(i + 1) or 0) + (px:byte(i + 2) or 0) + (px:byte(i + 3) or 0) > 96 then
				lit = lit + 1
				local c = math.floor(x * cols / w) + 1
				local r = math.floor(y * rows / h) + 1
				grid[r][c] = grid[r][c] + 1
			end
		end
	end
	pcall(function () manager.machine.video:snapshot() end)
	print(string.format("lit pixels: %d of %d", lit, w * h))
	for r = 1, rows do
		local line = {}
		for c = 1, cols do line[c] = grid[r][c] > 0 and "#" or "." end
		print(table.concat(line))
	end
end

MFA.frames = 0
MFA.notifier = emu.add_machine_frame_notifier(
	function ()
		MFA.frames = MFA.frames + 1
		local secs = MFA.frames / 60.0

		for _, s in ipairs(MFA.steps) do
			if not s.done and secs >= s.time then
				s.done = true
				emu.keypost(s.text)
			end
		end

		if MFA.dump > 0 and secs >= MFA.dump then
			screendump()
			manager.machine:exit()
		end
	end)
