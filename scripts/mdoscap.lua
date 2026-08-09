-- Console capture for the MAT85 machine, whose console is bit-banged over
-- the 8085 SID/SOD pins.  There is no I/O port to watch, so instead we tap
-- the opcode fetch at the entry of the MAT85 character output routine
-- (089Fh) and read the character out of register A.
--
--   MFA_LOG      output file
--   MFA_WCHAR    address of the output routine (default 0x089f)
--   MFA_SCRIPT   "seconds:text|..."   ~ = CR
--   MFA_QUIT     seconds until exit
--
-- NOTE: the tap and the notifier are kept in globals on purpose - if they
-- are garbage collected MAME silently unsubscribes them.

MFA = {}
MFA.out = io.open(os.getenv("MFA_LOG") or "/tmp/mfa-mdos.log", "w")
MFA.quitat = tonumber(os.getenv("MFA_QUIT") or "40")
MFA.wchar = tonumber(os.getenv("MFA_WCHAR") or "2207")     -- 0x089f

MFA.steps = {}
for item in string.gmatch(os.getenv("MFA_SCRIPT") or "", "[^|]+") do
	local t, text = string.match(item, "^([%d%.]+):(.*)$")
	if t then
		table.insert(MFA.steps, { time = tonumber(t), text = string.gsub(text, "~", "\r"), done = false })
	end
end

MFA.cpu = manager.machine.devices[":maincpu"]

MFA.tap = MFA.cpu.spaces["program"]:install_read_tap(MFA.wchar, MFA.wchar, "wchar",
	function (offset, data, mask)
		local a = MFA.cpu.state["A"].value & 0x7f
		if a >= 32 or a == 13 or a == 10 then
			MFA.out:write(string.char(a))
			MFA.out:flush()
		end
		return data
	end)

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
