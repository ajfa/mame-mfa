-- Automatic start for the MAT85+ / BFZ Mini-DOS machine.
--
-- Two things make a stopwatch the wrong tool here:
--
--  * MAT85 has no baud rate generator.  It measures the terminal speed from
--    the first character it receives and the routine counts six bit times,
--    which is exactly the low period of a SPACE.  Until that SPACE arrives
--    the monitor prints nothing at all.
--  * The console is bit-banged over SID/SOD and polled - there is no UART
--    and no buffer.  A character that arrives while the monitor is busy
--    printing is simply lost.  If the F of "F<CR>" is dropped and only the
--    CR survives, the prompt switches from "KMD >" to "KMD+>", and an F
--    typed there is the monitor's own FIND command, not the DOS.  That is
--    the failure this script exists to avoid.
--
-- So this script watches what the machine prints - by tapping the character
-- output routine at 089F - and only sends a key once the prompt it is
-- waiting for has actually appeared.
--
--   MFA_AUTO        "space"  only the auto-baud SPACE, stop at KMD >
--                   "dos"    ... then F, stop at the Mini-DOS menu (default)
--                   "dir"    ... then a directory listing of drive A
--   MFA_SCREENDUMP  seconds after which to dump the terminal screen and a
--                   snapshot, then exit - used to verify this file itself

MFA = {}
MFA.mode = os.getenv("MFA_AUTO") or "dos"
MFA.dump = tonumber(os.getenv("MFA_SCREENDUMP") or "0")
MFA.cpu = manager.machine.devices[":maincpu"]

local KMD = "KMD > "                        -- the MAT85 command prompt
local DOS = "BITTE BUCHSTABE EINGEBEN: "    -- the Mini-DOS menu prompt

-- Each step waits for a piece of text to be printed, then sends its keys.
-- Measured, not assumed: an F on its own is echoed and nothing happens - the
-- monitor reads a command line, so the carriage return is part of the
-- command.  The same goes for every letter of the Mini-DOS menu.
local SEQ = {
	space = {},
	dos   = { { KMD, "F\r" } },
	dir   = { { KMD, "F\r" }, { DOS, "D\r" }, { DOS, "A\r" } },
}

MFA.steps = SEQ[MFA.mode] or SEQ.dos
MFA.at = 1
MFA.seen = ""        -- rolling tail of what the machine has printed
MFA.printed = false

MFA.tap = MFA.cpu.spaces["program"]:install_read_tap(0x089f, 0x089f, "wchar",
	function (offset, data, mask)
		local c = MFA.cpu.state["A"].value & 0x7f
		MFA.printed = true
		if c >= 32 then
			MFA.seen = MFA.seen .. string.char(c)
		else
			MFA.seen = ""            -- a control character ends the line
		end
		if #MFA.seen > 120 then MFA.seen = string.sub(MFA.seen, -120) end

		local step = MFA.steps[MFA.at]
		if step and string.sub(MFA.seen, -#step[1]) == step[1] then
			MFA.at = MFA.at + 1
			MFA.seen = ""
			MFA.pending = step[2]    -- send it from the frame callback, not
		end                          -- from inside the tap
		return data
	end)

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

		-- The auto-baud SPACE, once.  Repeating it is not harmless: a second
		-- SPACE landing inside the measurement window corrupts the bit time
		-- constant and the console fills with garbage.  A single retry, only
		-- after enough silence that the CPU can only be parked in its
		-- receive loop, is safe.
		if not MFA.printed and (MFA.frames == 90 or MFA.frames == 480) then
			emu.keypost(" ")
		end

		if MFA.pending then
			local keys = MFA.pending
			MFA.pending = nil
			emu.keypost(keys)
		end

		if MFA.dump > 0 and secs >= MFA.dump then
			screendump()
			manager.machine:exit()
		end
	end)
