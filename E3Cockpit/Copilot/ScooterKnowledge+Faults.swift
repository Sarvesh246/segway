extension ScooterKnowledge {
    static let faults = #"""
    ERROR CODES (number flashing on the dashboard with beeps). The app can't read them, so ask what \
    number shows. Sources: Segway's guide for the sister E2 Pro and an E3/E3 Pro parts seller; treat \
    as very likely, not confirmed by Segway for the E3 Pro. "Service" = Segway support or a repair shop.
    10 dashboard communication: power off, reseat the dashboard cable, check for bent pins; then \
    dashboard or controller replacement. Common after water.
    11, 12, 13 controller or current sensing: restart once; if it returns, service.
    14 throttle sensor: make sure the throttle springs fully back and isn't touched while powering on. \
    If sticky, loosen the small hex screw (3 mm) under it, let it spring back, retighten gently. Then \
    cables, then throttle or dashboard.
    15 brake lever sensor: make sure the lever fully returns and isn't squeezed at power on, then restart.
    18 motor position (Hall) sensor: power off, reseat the motor cable; then motor.
    21 battery communication: reseat the battery cable (service job on this model); then battery.
    23 battery data abnormal: check battery details and firmware in Segway Mobility; then service.
    35, 40, 45 controller faults: service.
    39 battery temperature: let it rest 30+ minutes between 14 and 122 F, retry; then battery.
    42 motor not calibrated (procedure published for the sister model): off, hold the brake lever and \
    hold power up to 15 s until three beeps with the wheel still, restart. Otherwise service.
    50 motor: check the motor cable; then motor.
    51 overvoltage: almost always the wrong charger; rest, restart, use the original.
    52 motor blocked: check nothing jams the wheel, don't overload, rest a few minutes.
    53, 54 controller overcurrent or overload: rest a minute, restart, ride easier and lighter.
    """#

    static let troubleshooting = #"""
    DIAGNOSING (general scooter engineering unless it repeats the manual)
    Won't turn on: charge 3 s to wake a sleeping battery, then charge 30+ minutes; check the charger \
    light turns red, the port for water or bent pins, another outlet. Still dead: service.
    Won't charge: dry, clean port; original charger; 32 to 131 F. Green immediately on a low battery \
    suggests charger, port or battery fault.
    Turns on but won't move: kick above 2 mph first; release the brake lever fully; check it's unlocked \
    (CodeLock or app lock), activated, not in Walk mode, and for an error code.
    Feels slow or weak: check mode, custom speed limit, battery level (power drops as it empties), cold, \
    tire pressure, load, hills.
    Range dropped: tire pressure first, then mode, weather, brake drag, riding style, age. Full is 42 V; \
    a big voltage drop under throttle points to a tired or cold battery. Rule of thumb for spread between \
    cell groups at rest: under 30 mV healthy, over 100 mV worth a service check.
    Soft or flat tire: pump to 42 to 48 psi. If it drops again in days, check the valve core with soapy \
    water, then the tread for a puncture and the rim seal. Tubeless punctures in the tread can take a \
    plug or sealant; sidewall damage means a new tire. Rear wheel work means a hub motor, so use a shop.
    Weak or grabbing front brake: it's a cable drum. Adjust cable slack at the lever or hub adjuster a \
    quarter turn at a time; the wheel should spin freely when released and grip firmly before the lever \
    reaches the bar. Squealing or grinding: often too tight. Frayed cable: replace. Test slowly after.
    Stem wobble or creak: check the folding latch is fully closed, then the four handlebar screws to \
    9 Nm. Don't ride if it still moves.
    Rattle: find it by tapping fenders, kickstand, latch and screws; tighten gently, pad with rubber.
    Lost phone connection: stand close, close other scooter apps (only one app can hold the link at a \
    time), toggle Bluetooth, restart the scooter. In this app, "release to Segway app" hands it over.
    Recalls: none found naming the E3 or E3 Pro as of December 2026 (Segway has recalled other models); \
    cpsc.gov has current ones.
    STOP AT ONCE: swelling, burning smell, smoke, hissing, a battery or deck too hot to touch, a cracked \
    frame or stem, brakes that don't work, or a latch that won't lock. Don't charge or ride; move it \
    outdoors away from anything flammable if safe, and call Segway or emergency services for fire. Never \
    open the battery pack.
    """#
}
