-- Automatic start for the MAT85+ / BFZ Mini-DOS machine.
--
-- MAT85 has no baud rate generator: it measures the terminal speed from the
-- first character it receives, and the routine counts six bit times, which is
-- exactly the low period of a SPACE.  Until that SPACE arrives the monitor
-- prints nothing at all - the screen just sits there with a cursor.  This
-- script sends it, waits for the banner and then walks into the DOS, so
-- nothing has to be typed by hand.  The keyboard is yours from then on.
--
--   MFA_AUTO        "space"  only the auto-baud SPACE (stop at KMD >)
--                   "dos"    SPACE and then F <CR> to enter Mini-DOS (default)
--                   "dir"    ... and then a directory listing of drive A
--   MFA_SCREENDUMP  seconds after which to dump the terminal screen as a
--                   coarse map and exit - used to verify this file itself

MFA = {}
MFA.mode = os.getenv("MFA_AUTO") or "dos"
MFA.dump = tonumber(os.getenv("MFA_SCREENDUMP") or "0")

-- Timings are generous on purpose: the machine is a 2 MHz 8085 talking at
-- 2400 baud, and the banner alone takes a couple of seconds to print.
local SEQ = {
	space = { { 1.5, " " } },
	dos   = { { 1.5, " " }, { 6.0, "F\r" } },
	dir   = { { 1.5, " " }, { 6.0, "F\r" }, { 10.0, "D\r" }, { 14.0, "A\r" } },
}

MFA.steps = {}
for _, s in ipairs(SEQ[MFA.mode] or SEQ.dos) do
	table.insert(MFA.steps, { time = s[1], text = s[2], done = false })
end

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
