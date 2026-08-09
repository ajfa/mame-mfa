// license:BSD-3-Clause
// copyright-holders:ajfa
/***************************************************************************

Mikrocomputer fuer Ausbildung (MFA) - disk based configurations
Berufsfoerderungszentrum Essen

The MFA is a modular 8085 based training computer. The plain cassette
based machine is emulated in mfabfz.cpp. This driver adds the floppy
disk module (4.7. Floppy Disk Baugruppe) and the two disk operating
systems that were used with it.

Common to both machines - the WD1793 based floppy card at 0C0h:

    0C0h  command / status    0C1h  track       0C2h  sector
    0C3h  data
    0C4h  drive select: d0 drive A, d1 drive B, d2 density
                        (0 = double, 1 = single), d3 side
    0C8h  wait port - any write stalls the CPU (READY line) until the
          1793 raises DRQ or finishes the command (INTRQ)

INTRQ of the 1793 is wired to the RST5.5 input of the 8085.


mfacpm - the open source CP/M 2.2 package by Mike Douglas and
Robert Flossmann (http://deramp.com/downloads/mfa_computer/):

- 8085 CPU card (4 MHz crystal, 2 MHz CPU clock)
- 64K RAM card with a bankable 2K boot EPROM at address 0. The EPROM
  is switched out (RAM switched in) by reading address 0FF00h.
- serial cards (8251) at 0A0h (console, 9600 8N1), 090h and 0F0h
- printer card (8255) at 0E0h
- 720K disks: 80 tracks, 9 sectors of 512 bytes, 2 sides

    mame mfacpm -flop1 MCPM720.imd
    type B at the monitor prompt to boot CP/M


mfamdos - MAT85+ with the BFZ Mini-DOS 1.4 extension (1985):

- MAT85+ 16K monitor/BASIC/SPS in EPROM at 0000-3FFF
- Mini-DOS 1.4 in EPROM at 4000-4FFF. MAT85, SPS and BASIC test for a
  JMP at 4000h/4003h/4006h to find the extension.
- 32K RAM card at 8000-FFFF
- console bit-banged over the SID/SOD pins of the 8085, 7N2. There is no
  baud rate generator: MAT85 measures the bit time from the first character
  it receives and the routine counts six bit times, so that character has to
  be a SPACE (start bit plus five zero data bits). Until then the monitor
  prints nothing at all.
- 320K disks: 40 tracks, 8 sectors of 512 bytes, 2 sides

    mame mfamdos -flop1 blank.img
    press SPACE, then type F at the MAT85 prompt to enter Mini-DOS

****************************************************************************/

#include "emu.h"

#include "bus/rs232/rs232.h"
#include "cpu/i8085/i8085.h"
#include "imagedev/floppy.h"
#include "machine/clock.h"
#include "machine/i8251.h"
#include "machine/i8255.h"
#include "machine/wd_fdc.h"

#include "formats/imd_dsk.h"
#include "formats/pc_dsk.h"
#include "formats/td0_dsk.h"


namespace {

/***************************************************************************
    Base class - the floppy disk card that both machines share
***************************************************************************/

class mfa_disk_state : public driver_device
{
public:
	mfa_disk_state(const machine_config &mconfig, device_type type, const char *tag)
		: driver_device(mconfig, type, tag)
		, m_maincpu(*this, "maincpu")
		, m_fdc(*this, "fdc")
		, m_floppy(*this, "fdc:%u", 0U)
	{ }

protected:
	virtual void machine_start() override ATTR_COLD;
	virtual void machine_reset() override ATTR_COLD;

	void fdc_card(machine_config &config, const char *drive) ATTR_COLD;
	void fdc_io(address_map &map) ATTR_COLD;

	required_device<i8085a_cpu_device> m_maincpu;

private:
	// arbitrary id for the scheduler trigger used by the FDC wait port
	static constexpr int TRIGGER_FDC = 1793;

	uint8_t fdc_status_r();
	void fdc_cmd_w(uint8_t data);
	void fdc_sel_w(uint8_t data);
	void fdc_wait_w(uint8_t data);
	void fdc_drq_w(int state);
	void fdc_intrq_w(int state);

	static void floppy_formats(format_registration &fr);

	required_device<fd1793_device> m_fdc;
	required_device_array<floppy_connector, 2> m_floppy;

	bool m_drq = false;
	bool m_intrq = false;
	bool m_cmd_active = false;
};


uint8_t mfa_disk_state::fdc_status_r()
{
	return m_fdc->status_r();
}

void mfa_disk_state::fdc_cmd_w(uint8_t data)
{
	// remember that a command is in progress so that the wait port knows
	// whether it may stall the CPU
	if ((data & 0xf0) != 0xd0)      // force interrupt is handled separately
		m_cmd_active = true;

	m_fdc->cmd_w(data);
}

void mfa_disk_state::fdc_sel_w(uint8_t data)
{
	floppy_image_device *floppy = nullptr;

	if (BIT(data, 0))
		floppy = m_floppy[0]->get_device();
	else if (BIT(data, 1))
		floppy = m_floppy[1]->get_device();

	m_fdc->set_floppy(floppy);
	m_fdc->dden_w(BIT(data, 2));    // 1 = single density (FM)

	// selecting a drive also starts its motor
	for (auto &connector : m_floppy)
	{
		floppy_image_device *const dev = connector->get_device();
		if (dev)
			dev->mon_w((dev == floppy) ? 0 : 1);
	}

	if (floppy)
		floppy->ss_w(BIT(data, 3));
}

// Writing the wait port inserts wait states until the 1793 has a byte
// available (DRQ) or has finished the command (INTRQ).
void mfa_disk_state::fdc_wait_w(uint8_t data)
{
	if (!machine().side_effects_disabled() && m_cmd_active && !m_drq && !m_intrq)
		m_maincpu->spin_until_trigger(TRIGGER_FDC);
}

void mfa_disk_state::fdc_drq_w(int state)
{
	m_drq = bool(state);

	if (state)
		machine().scheduler().trigger(TRIGGER_FDC);
}

void mfa_disk_state::fdc_intrq_w(int state)
{
	m_intrq = bool(state);

	if (state)
	{
		m_cmd_active = false;
		machine().scheduler().trigger(TRIGGER_FDC);
	}

	m_maincpu->set_input_line(I8085_RST55_LINE, state ? ASSERT_LINE : CLEAR_LINE);
}

void mfa_disk_state::fdc_io(address_map &map)
{
	map(0xc0, 0xc0).rw(FUNC(mfa_disk_state::fdc_status_r), FUNC(mfa_disk_state::fdc_cmd_w));
	map(0xc1, 0xc1).rw(m_fdc, FUNC(fd1793_device::track_r), FUNC(fd1793_device::track_w));
	map(0xc2, 0xc2).rw(m_fdc, FUNC(fd1793_device::sector_r), FUNC(fd1793_device::sector_w));
	map(0xc3, 0xc3).rw(m_fdc, FUNC(fd1793_device::data_r), FUNC(fd1793_device::data_w));
	map(0xc4, 0xc4).w(FUNC(mfa_disk_state::fdc_sel_w));
	map(0xc8, 0xc8).w(FUNC(mfa_disk_state::fdc_wait_w));
}

void mfa_disk_state::floppy_formats(format_registration &fr)
{
	fr.add_mfm_containers();
	fr.add(FLOPPY_PC_FORMAT);
	fr.add(FLOPPY_IMD_FORMAT);
	fr.add(FLOPPY_TD0_FORMAT);
}

static void mfa_floppies(device_slot_interface &device)
{
	device.option_add("35dd", FLOPPY_35_DD);
	device.option_add("525dd", FLOPPY_525_DD);
}

void mfa_disk_state::fdc_card(machine_config &config, const char *drive)
{
	// The disk transfers are driven by wait states, so the CPU has to be
	// resumed the moment the 1793 raises DRQ - a coarse scheduling quantum
	// costs enough time per byte to produce lost data errors.
	config.set_perfect_quantum(m_maincpu);

	FD1793(config, m_fdc, 1_MHz_XTAL);
	m_fdc->intrq_wr_callback().set(FUNC(mfa_disk_state::fdc_intrq_w));
	m_fdc->drq_wr_callback().set(FUNC(mfa_disk_state::fdc_drq_w));

	for (auto &floppy : m_floppy)
		FLOPPY_CONNECTOR(config, floppy, mfa_floppies, drive, mfa_disk_state::floppy_formats).enable_sound(true);
}

void mfa_disk_state::machine_start()
{
	save_item(NAME(m_drq));
	save_item(NAME(m_intrq));
	save_item(NAME(m_cmd_active));
}

void mfa_disk_state::machine_reset()
{
	m_drq = false;
	m_intrq = false;
	m_cmd_active = false;
}


/***************************************************************************
    CP/M machine
***************************************************************************/

class mfacpm_state : public mfa_disk_state
{
public:
	mfacpm_state(const machine_config &mconfig, device_type type, const char *tag)
		: mfa_disk_state(mconfig, type, tag)
		, m_ram(*this, "mainram")
		, m_promview(*this, "prom")
		, m_uart(*this, "uart%u", 1U)
	{ }

	void mfacpm(machine_config &config) ATTR_COLD;

protected:
	virtual void machine_reset() override ATTR_COLD;

private:
	void mem_map(address_map &map) ATTR_COLD;
	void io_map(address_map &map) ATTR_COLD;

	uint8_t prom_off_r(offs_t offset);
	void ram_ff00_w(offs_t offset, uint8_t data);

	required_shared_ptr<uint8_t> m_ram;
	memory_view m_promview;
	required_device_array<i8251_device, 3> m_uart;
};

// reading 0FF00h switches the 2K boot EPROM out and the RAM below it in
uint8_t mfacpm_state::prom_off_r(offs_t offset)
{
	if (!machine().side_effects_disabled())
		m_promview.disable();

	return m_ram[0xff00 + offset];
}

void mfacpm_state::ram_ff00_w(offs_t offset, uint8_t data)
{
	m_ram[0xff00 + offset] = data;
}

void mfacpm_state::mem_map(address_map &map)
{
	map(0x0000, 0xffff).ram().share("mainram");
	map(0x0000, 0x07ff).view(m_promview);
	m_promview[0](0x0000, 0x07ff).rom().region("prom", 0);
	map(0xff00, 0xff00).rw(FUNC(mfacpm_state::prom_off_r), FUNC(mfacpm_state::ram_ff00_w));
}

void mfacpm_state::io_map(address_map &map)
{
	map.unmap_value_high();
	map.global_mask(0xff);
	fdc_io(map);
	map(0x90, 0x91).rw(m_uart[1], FUNC(i8251_device::read), FUNC(i8251_device::write));
	map(0xa0, 0xa1).rw(m_uart[0], FUNC(i8251_device::read), FUNC(i8251_device::write));
	map(0xe0, 0xe3).rw("ppi", FUNC(i8255_device::read), FUNC(i8255_device::write));
	map(0xf0, 0xf1).rw(m_uart[2], FUNC(i8251_device::read), FUNC(i8251_device::write));
}

void mfacpm_state::machine_reset()
{
	mfa_disk_state::machine_reset();

	m_promview.select(0);           // EPROM visible at address 0 after reset

	// no hardware handshake on the serial cards
	for (auto &uart : m_uart)
		uart->write_cts(0);
}

static DEVICE_INPUT_DEFAULTS_START( terminal_9600 )
	DEVICE_INPUT_DEFAULTS( "RS232_RXBAUD", 0xff, RS232_BAUD_9600 )
	DEVICE_INPUT_DEFAULTS( "RS232_TXBAUD", 0xff, RS232_BAUD_9600 )
	DEVICE_INPUT_DEFAULTS( "RS232_DATABITS", 0xff, RS232_DATABITS_8 )
	DEVICE_INPUT_DEFAULTS( "RS232_PARITY", 0xff, RS232_PARITY_NONE )
	DEVICE_INPUT_DEFAULTS( "RS232_STOPBITS", 0xff, RS232_STOPBITS_1 )
DEVICE_INPUT_DEFAULTS_END

void mfacpm_state::mfacpm(machine_config &config)
{
	I8085A(config, m_maincpu, 4_MHz_XTAL);
	m_maincpu->set_addrmap(AS_PROGRAM, &mfacpm_state::mem_map);
	m_maincpu->set_addrmap(AS_IO, &mfacpm_state::io_map);

	// serial card at 0A0h - console
	I8251(config, m_uart[0], 4_MHz_XTAL / 2);
	m_uart[0]->txd_handler().set("rs232a", FUNC(rs232_port_device::write_txd));
	m_uart[0]->dtr_handler().set("rs232a", FUNC(rs232_port_device::write_dtr));
	m_uart[0]->rts_handler().set("rs232a", FUNC(rs232_port_device::write_rts));

	rs232_port_device &rs232a(RS232_PORT(config, "rs232a", default_rs232_devices, "terminal"));
	rs232a.rxd_handler().set(m_uart[0], FUNC(i8251_device::write_rxd));
	rs232a.set_option_device_input_defaults("terminal", DEVICE_INPUT_DEFAULTS_NAME(terminal_9600));

	clock_device &uart1_clock(CLOCK(config, "uart1_clock", 9600 * 16));
	uart1_clock.signal_handler().set(m_uart[0], FUNC(i8251_device::write_txc));
	uart1_clock.signal_handler().append(m_uart[0], FUNC(i8251_device::write_rxc));

	// serial card at 090h
	I8251(config, m_uart[1], 4_MHz_XTAL / 2);
	m_uart[1]->txd_handler().set("rs232b", FUNC(rs232_port_device::write_txd));

	rs232_port_device &rs232b(RS232_PORT(config, "rs232b", default_rs232_devices, nullptr));
	rs232b.rxd_handler().set(m_uart[1], FUNC(i8251_device::write_rxd));

	clock_device &uart2_clock(CLOCK(config, "uart2_clock", 9600 * 16));
	uart2_clock.signal_handler().set(m_uart[1], FUNC(i8251_device::write_txc));
	uart2_clock.signal_handler().append(m_uart[1], FUNC(i8251_device::write_rxc));

	// serial card at 0F0h
	I8251(config, m_uart[2], 4_MHz_XTAL / 2);
	m_uart[2]->txd_handler().set("rs232c", FUNC(rs232_port_device::write_txd));

	rs232_port_device &rs232c(RS232_PORT(config, "rs232c", default_rs232_devices, nullptr));
	rs232c.rxd_handler().set(m_uart[2], FUNC(i8251_device::write_rxd));

	clock_device &uart3_clock(CLOCK(config, "uart3_clock", 9600 * 16));
	uart3_clock.signal_handler().set(m_uart[2], FUNC(i8251_device::write_txc));
	uart3_clock.signal_handler().append(m_uart[2], FUNC(i8251_device::write_rxc));

	// printer card at 0E0h
	i8255_device &ppi(I8255(config, "ppi"));
	ppi.in_pc_callback().set_constant(0xff);

	fdc_card(config, "35dd");
}


/***************************************************************************
    MAT85+ with Mini-DOS machine
***************************************************************************/

class mfamdos_state : public mfa_disk_state
{
public:
	mfamdos_state(const machine_config &mconfig, device_type type, const char *tag)
		: mfa_disk_state(mconfig, type, tag)
	{ }

	void mfamdos(machine_config &config) ATTR_COLD;

private:
	void mem_map(address_map &map) ATTR_COLD;
	void io_map(address_map &map) ATTR_COLD;
};

void mfamdos_state::mem_map(address_map &map)
{
	map.unmap_value_high();
	map(0x0000, 0x4fff).rom().region("roms", 0);
	map(0x8000, 0xffff).ram();
}

void mfamdos_state::io_map(address_map &map)
{
	map.unmap_value_high();
	map.global_mask(0xff);
	fdc_io(map);
}

// Decoded off the SOD pin: the frame is a start bit, seven data bits LSB
// first and then stop bits, so 7N2.  The bit period is not generated by any
// baud rate hardware - MAT85 measures it from the first character it
// receives (see the SPACE note above), which is why any rate the 2 MHz 8085
// can shift out works, and 2400 is what the manuals use.
static DEVICE_INPUT_DEFAULTS_START( terminal_2400 )
	DEVICE_INPUT_DEFAULTS( "RS232_RXBAUD", 0xff, RS232_BAUD_2400 )
	DEVICE_INPUT_DEFAULTS( "RS232_TXBAUD", 0xff, RS232_BAUD_2400 )
	DEVICE_INPUT_DEFAULTS( "RS232_DATABITS", 0xff, RS232_DATABITS_7 )
	DEVICE_INPUT_DEFAULTS( "RS232_PARITY", 0xff, RS232_PARITY_NONE )
	DEVICE_INPUT_DEFAULTS( "RS232_STOPBITS", 0xff, RS232_STOPBITS_2 )
DEVICE_INPUT_DEFAULTS_END

void mfamdos_state::mfamdos(machine_config &config)
{
	I8085A(config, m_maincpu, 4_MHz_XTAL);
	m_maincpu->set_addrmap(AS_PROGRAM, &mfamdos_state::mem_map);
	m_maincpu->set_addrmap(AS_IO, &mfamdos_state::io_map);
	m_maincpu->in_sid_func().set("rs232", FUNC(rs232_port_device::rxd_r));
	m_maincpu->out_sod_func().set("rs232", FUNC(rs232_port_device::write_txd)).invert();

	rs232_port_device &rs232(RS232_PORT(config, "rs232", default_rs232_devices, "terminal"));
	rs232.set_option_device_input_defaults("terminal", DEVICE_INPUT_DEFAULTS_NAME(terminal_2400));

	fdc_card(config, "525dd");
}


static INPUT_PORTS_START( mfa )
INPUT_PORTS_END


ROM_START( mfacpm )
	ROM_REGION( 0x0800, "prom", 0 )
	ROM_LOAD( "mfamon14.bin", 0x0000, 0x0800, CRC(b013a8e8) SHA1(d2a7c797d4317822298f535775f6dc00ea437058) )
ROM_END

ROM_START( mfamdos )
	ROM_REGION( 0x5000, "roms", 0 )
	ROM_LOAD( "mfa_mat85_16k.bin", 0x0000, 0x4000, CRC(7c278da2) SHA1(f1908efe1bcf69252442b7f2c18f36c0de2f8ff5) )
	ROM_LOAD( "minidos14.bin",     0x4000, 0x1000, CRC(744fca50) SHA1(6e061b87ebd5dba2eb2cacc02f4355dc16c4c12d) )
ROM_END

} // anonymous namespace


/*    YEAR  NAME     PARENT  COMPAT  MACHINE  INPUT  CLASS          INIT        COMPANY                          FULLNAME                                          FLAGS */
COMP( 1985, mfacpm,  0,      0,      mfacpm,  mfa,   mfacpm_state,  empty_init, "Berufsfoerderungszentrum Essen", "Mikrocomputer fuer Ausbildung (CP/M)",           MACHINE_SUPPORTS_SAVE )
COMP( 1985, mfamdos, 0,      0,      mfamdos, mfa,   mfamdos_state, empty_init, "Berufsfoerderungszentrum Essen", "Mikrocomputer fuer Ausbildung (MAT85+/Mini-DOS)", MACHINE_SUPPORTS_SAVE | MACHINE_NOT_WORKING )
