-- MFA console capture / keystroke injection for headless MAME runs.
--
-- Taps writes to the 8251 data port (0A0h) of the console serial card and
-- appends them to a log file, then posts a scripted sequence of keystrokes
-- through the natural keyboard (which reaches the rs232 terminal).
--
-- Configure through environment variables:
--   MFA_LOG      output file (default /tmp/mfa-console.log)
--   MFA_PORT     console data port to tap (default 0xa0, 0 = do not tap)
--   MFA_SCRIPT   "seconds:text|seconds:text|..."   ~ is translated to \r
--   MFA_QUIT     seconds after which MAME exits
--
-- NOTE: the tap and the notifier are kept in globals on purpose - if they
-- are garbage collected MAME silently unsubscribes them.

MFA = {}

MFA.logname = os.getenv("MFA_LOG") or "/tmp/mfa-console.log"
MFA.out = io.open(MFA.logname, "w")
MFA.quitat = tonumber(os.getenv("MFA_QUIT") or "40")
MFA.port = tonumber(os.getenv("MFA_PORT") or "160")   -- 0xa0

MFA.steps = {}
for item in string.gmatch(os.getenv("MFA_SCRIPT") or "", "[^|]+") do
	local t, text = string.match(item, "^([%d%.]+):(.*)$")
	if t then
		table.insert(MFA.steps, { time = tonumber(t), text = string.gsub(text, "~", "\r"), done = false })
	end
end

if MFA.port ~= 0 then
	local iospace = manager.machine.devices[":maincpu"].spaces["io"]
	MFA.tap = iospace:install_write_tap(MFA.port, MFA.port, "mfacon",
		function (offset, data, mask)
			MFA.out:write(string.char(data & 0xff))
			MFA.out:flush()
			return data
		end)
end

MFA.frames = 0
MFA.notifier = emu.add_machine_frame_notifier(
	function ()
		MFA.frames = MFA.frames + 1
		local secs = MFA.frames / 60.0

		for _, s in ipairs(MFA.steps) do
			if not s.done and secs >= s.time then
				s.done = true
				MFA.out:write(string.format("\n[[[ %.1fs posting %q ]]]\n", secs, s.text))
				MFA.out:flush()
				emu.keypost(s.text)
			end
		end

		if secs >= MFA.quitat then
			MFA.out:write("\n[[[ quit ]]]\n")
			MFA.out:close()
			manager.machine:exit()
		end
	end)
