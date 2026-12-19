/// What Copilot knows about the Segway Ninebot E3 Pro, written in our own words.
/// Sources (read December 2026): Segway's E3 Series user manual and E3 Pro spec page, Segway's
/// self-test guide for the sister model E2 Pro, and an independent E3/E3 Pro error-code list.
enum ScooterKnowledge {
    static var guide: String { [specs, controls, care, faults, troubleshooting].joined(separator: "\n\n") }

    static let specs = #"""
    SCOOTER GUIDE: Segway Ninebot E3 Pro (model 051902U). From Segway's manual unless marked.
    Power: 400 W rated, 800 W peak rear hub motor. 36 V battery, 368 Wh, 10.2 Ah, 42 V when full. \
    The app reads 10 cell groups in series. Charger 41 V 1.7 A (never above 42 V), about 7 hours.
    Speed limits: Walk 3 mph, Eco 9 mph, Drive 15 mph, Sport 20 mph.
    Claimed range in ideal tests (75 kg rider, about 25 C, flat, full throttle): Sport 17.5 mi, \
    Drive 25 mi, Eco 34 mi. Real range is usually lower with weight, hills, cold, wind, soft tires, \
    stop-and-go and an ageing battery.
    Body: 40 lb (18 kg), max load 265 lb (120 kg), age 16+, height 5'3" or more, slopes up to about 18%. \
    45.9 x 22.2 x 48.6 in open, 48.6 x 22.2 x 17.5 in folded.
    Tires: 10 inch tubeless, 42 to 48 psi. Front and rear elastomer shocks (rubber blocks, not adjustable).
    Brakes: front drum (cable, inside the hub) plus rear electronic brake.
    Weather: IPX5 means it resists water spray, not soaking. The manual says not to ride in rain or \
    puddles, and water damage from immersion isn't covered by warranty.
    Temperatures: ride 14 to 113 F, charge 32 to 131 F, store 14 to 140 F.
    Battery protection: overcharge, over-discharge, short circuit, overcurrent and heat.
    Other: 4 W headlight, turn signals, brake light, under-deck colour lights, traction control, \
    Apple Find My, Segway Mobility app, optional external battery sold separately.
    """#

    static let controls = #"""
    CONTROLS (manual)
    Power button: press to turn on; hold 2 s to turn off; once on, press = headlight, double press = \
    change speed mode, triple press = under-deck lights. Taillight flashes when braking; it glows dim \
    while the headlight is on.
    Turn signals: press left or right, press again to cancel; hold either 2 s for hazard flashers.
    Starting: kick off first. The throttle does nothing until about 2 mph (adjustable kick-start speed).
    Braking: release the throttle and squeeze the brake lever.
    Dashboard: speed, battery (red under 10%), mode, headlight, tire pressure reminder, Bluetooth, lock, \
    traction control, warning triangle (an error is stored), external battery, cruise.
    Segway Mobility app only: activation, firmware updates, Walk mode, custom mode speeds, start speed, \
    units, traction control (off by default), energy recovery (off by default; Standard or Weak), \
    cruise control, CodeLock, Find My.
    Cruise: enable in the app, then above 3 mph hold the throttle steady over 3 s until a long beep. \
    Brake, or release and press the throttle again, to cancel.
    Energy recovery: slows the scooter and returns a little charge when you let go of the throttle. It \
    stays on until turned off, isn't shown on the dashboard, and never replaces the brake.
    CodeLock: a four-digit code entered on the scooter; each throttle press adds one, a brake squeeze \
    confirms each digit.
    Find My, scooter on and unlocked: pair by squeezing the brake 3 times then pressing power once; \
    reset with 5 squeezes; show serial number with 8; toggle the beacon with 9.
    A new scooter that keeps beeping and tops out at 6 mph has not been activated in Segway Mobility.
    Folding: lift the snap hook, press the latch button, open the folding latch with a firm push, fold \
    and hook onto the rear. Unfolding: push the stem up and forward until it clicks, close the latch. \
    Never ride if the latch won't lock.
    Assembly: handlebar screws 9 (+/-1) Nm with a 4 mm hex key; join the purple connectors arrows \
    facing; the brake cable must not wrap around the stem.
    """#

    static let care = #"""
    CARE AND SAFETY (manual)
    Charge only with the original charger, with a dry port, attended; unplug after. Red light on the \
    charger = charging, green = trickle or finished.
    Battery sleep: below 30% and unused about 7 days it can sleep and refuse to turn on. Plug in the \
    charger for at least 3 seconds to wake it. Keep it charged in storage; store cool, dry, out of sun.
    Low tire pressure damages tires, hurts handling and can overheat the motor until it cuts out.
    Cross bumps at 3 to 6 mph, avoid potholes, don't use a phone or earphones, don't hang loads on the \
    handlebar, don't touch the brake hub or motor right after riding (hot).
    Some US states cap on-road speed; choose a lower mode where needed.
    """#
}
