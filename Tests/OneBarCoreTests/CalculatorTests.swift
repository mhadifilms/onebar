#if !ONEBAR_PORTABLE_TESTS
import XCTest
#endif
import Foundation
@testable import onebar

final class CalculatorTests: XCTestCase {
    private func check(_ cases: [(String, String)]) {
        for (input, expected) in cases {
            let answer = Calculator.answer(input)
            XCTAssertEqual(answer?.value, expected, input)
            XCTAssertEqual(answer?.copyText, expected, input)
            XCTAssertFalse(answer?.detail.isEmpty ?? true, input)
            XCTAssertFalse(answer?.symbol.isEmpty ?? true, input)
        }
    }

    func testExpressions() throws {
        check([
            ("2+2", "4"), ("2 + 3 * 4", "14"), ("(2 + 3) × 4", "20"), ("2(3+4)", "14"),
            ("22 ÷ 4", "5.5"), ("3x4", "12"), ("1 − 12", "-11"), ("2^3^2", "512"),
            ("2**10", "1024"), ("3²+2³", "17"), ("-2^2", "-4"), ("2^-3", "0.125"),
            ("−(5 - 8)", "3"), ("(7+1) / 2 - 1 =", "3"), ("=100", "100"),
            ("1/3", "0.333333333333"), ("0.1 + 0.2", "0.3"), ("4.2e3 + .5", "4200.5"),
            ("1,234,567 + 9", "1234576"), ("0.1 * 1,200.50", "120.05"),
            ("200 + 15%", "230"), ("125-20%", "100"), ("200 * 15%", "30"),
            ("17 % 5", "2"), ("17 mod 5", "2"), ("12.5%", "0.125"),
            ("sqrt(144)", "12"), ("√81", "9"), ("sqrt(1 + 8)", "3"),
            ("abs(-8)", "8"), ("floor(9.8)", "9"), ("ceil(7.1)", "8"),
            ("round(13.51)", "14"), ("ln(e)", "1"), ("log(100)", "2"), ("2π", "6.28318530718"),
            ("sin(π/2)", "1"), ("sin(30°)", "0.5"), ("cos(0)", "1"), ("tan(45°)", "1"),
            ("cos(90°)", "0"), ("sin(pi)", "0"), ("log10(1000)", "3"),
            ("0!", "1"), ("(2+3)!", "120"), ("3+4!", "27"), ("33 mod -2", "1"),
            ("3000000 - 2", "2999998"), ("3/4 of 120", "90"), ("20% of (50 + 25)", "15")
        ])
        XCTAssertEqual(Calculator.compute("1000000-1234"), 998766)
        XCTAssertEqual(Calculator.compute("((9.5 + 0.5) / 2)"), 5)
        XCTAssertEqual(Calculator.compute("1e-3"), 0.001)
        for invalid in ["3/0","1 ket","cos(0)","2^100","2+2\n", "1; open()"] {
            XCTAssertNil(Calculator.compute(invalid), invalid)
        }
    }

    func testUnits() throws {
        XCTAssertEqual(CalculatorUnits.elapsed(Double(60).nextDown), "1 min")
        XCTAssertEqual(CalculatorUnits.elapsed(Double(3600).nextUp), "1 hr")
        XCTAssertEqual(CalculatorUnits.elapsed(0.125), "0.125 sec")
        check([
            ("5km in m", "5000 m"), ("convert 1 mile to km", "1.609344 km"),
            ("1 mi in kilomters", "1.609344 km"), ("3 metres to centimetres", "300 cm"),
            ("2.54cm in in", "1 in"), ("5'11\" to cm", "180.34 cm"),
            ("5′ 11″ in cm", "180.34 cm"), ("6 feet 2 inches to meters", "1.8796 m"),
            ("180 cm to feet and inches", "5′ 10.87″"), ("1 nmi to m", "1852 m"),
            ("5 square meters to cm2", "50000 cm²"), ("500 sq ft to m²", "46.45152 m²"),
            ("1 lb in grams", "453.59237 g"), ("1 lb 4 oz to ounces", "20 oz"), ("2kg → g", "2000 g"),
            ("1/2 cup in tbsp", "8 tbsp"), ("1 1/2 cups in ml", "354.88235475 mL"),
            ("3 tsp in tablespoons", "1 tbsp"), ("1 gal to liters", "3.785411784 L"),
            ("1 cup in oz", "8 fl oz"), ("1 pint to cups", "2 cups"), ("1 m³ in liters", "1000 L"),
            ("32°F to c", "0 °C"), ("0 celsius in F", "32 °F"), ("-40f in c", "-40 °C"),
            ("212 degrees Fahrenheit to Celsius", "100 °C"), ("273.15K to c", "0 °C"),
            ("100 C to kelvin", "373.15 K"), ("180 degrees in radians", "3.14159265359 rad"),
            ("2h30m in seconds", "9000 s"), ("2h 30m in minutes", "150 min"),
            ("2 hours 4 mins 1 second in s", "7441 s"), ("90m to hours", "1.5 h"),
            ("1.5 days in hours", "36 h"), ("2500 ms in s", "2.5 s"), ("60mph to kph", "96.56064 km/h"),
            ("100 km/h in m/s", "27.7777777778 m/s"), ("1 gb to mb", "1000 MB"),
            ("1 MB to Mb", "8 Mb"), ("1 GB to bytes", "1000000000 B"), ("1 GiB in MiB", "1024 MiB"),
            ("1 GiB to MB", "1073.741824 MB"), ("100 Mbps to MB/s", "12.5 MB/s"),
            ("how long to upload 80 GB at 50 Mbps?", "3 hr 33 min 20 sec"),
            ("How long will it take to download 10 GB at 100 MB/s?", "1 min 40 sec"),
            ("1 GiB @ 128 MiB/s", "8 sec"), ("500MB at 1Gbps", "4 sec"),
            ("10 GB at 100 Mbps in seconds", "800 s"), ("10 GB at 100 MBps in seconds", "100 s"),
            ("how big is 45 min at 100 Mbps?", "33.75 GB"), ("90 min at 50 Mbps in GB", "33.75 GB"),
            ("how much space for 1 hour at 100 MB/s", "360 GB"), ("12 seconds at 8 Mbps", "12 MB"),
            ("2 h at 2 GiB/s in TiB", "14.0625 TiB"), ("1 h at 1 Gbps", "450 GB"),
            ("1 MB/s to Mbps", "8 Mb/s"), ("2 TB in bytes", "2000000000000 B"),
            ("1 kWh in joules", "3600000 J"), ("1 bar to kPa", "100 kPa"),
            ("2 hours and 30 minutes to hours", "2.5 h"), ("1h + 30m in hours", "1.5 h"),
            ("kg to lbs", "2.20462262185 lb"), ("1 mile per hour to km/h", "1.609344 km/h"),
            ("aspect ratio of 3840x2160", "16:9"), ("1920×1080 aspect ratio", "16:9"),
            ("4:5 at 1080 wide", "1080 × 1350 px"), ("9:16 at 1920 high", "1080 × 1920 px"),
            ("2.39:1 at 4096 px wide", "4096 × 1714 px"), ("255 to hex", "0xFF"),
            ("0xff to decimal", "255"), ("10 to binary", "0b1010"), ("1010 binary to hex", "0xA")
        ])
    }

    func testNaturalLanguage() throws {
        check([
            ("what is 8 plus 4?", "12"), ("how much is 90 divided by 5?", "18"),
            ("what’s 7 times 6", "42"), ("calculate 7 minus 10", "-3"), ("5 squared", "25"),
            ("square root of 81", "9"), ("what is 2 to the power of 8", "256"),
            ("15% of 80", "12"), ("what's 20 percent of $65", "$13.00"), ("20% off 75", "60"),
            ("decrease 140 by 15%", "119"), ("increase 20 by 5 percent", "21"),
            ("what percent of 80 is 20", "25%"), ("what percentage is 30 of 150", "20%"),
            ("88 is what percent of 400", "22%"), ("percentage change from 50 to 25", "-50%"),
            ("percent change from 25 to 40", "60%"), ("$90 + 15%", "$103.50"),
            ("£5.50 + £2.50", "£8.00"), ("20% tip on $84 split 3 ways", "$33.60"),
            ("tip 15% on $100", "$15.00"), ("$50 with a 20% tip", "$60.00"),
            ("split $90 between 3 people", "$30.00"), ("split €45 3 ways", "€15.00"),
            ("how many hours in a day?", "24 h"), ("How many days are there in 2 weeks", "14 d"),
            ("how many minutes are in an hour", "60 min"), ("how many inches in 2 feet", "24 in"),
            ("add 3 to 7","10"), ("subtract 3 from 10","7"), ("multiply 9 by 5","45"),
            ("divide 48 by 12","4"), ("double 24","48"), ("half of 8","4"), ("a quarter of 28","7"),
            ("5 cubed","125"), ("sqrt 121","11"), ("50% of $8.01","$4.01"), ("$1-$1.05","-$0.05"),
            ("20%off $90", "$72.00"), ("30 is 20% of what", "150")
        ])
        XCTAssertEqual(Calculator.answer("20% tip on $84 split 3 ways")?.detail, "Each · Tip $16.80 · Total $100.80")
        XCTAssertEqual(Calculator.answer("25% off $80")?.detail, "Save $20.00")
    }

    func testFallthrough() throws {
        for text in [
            "upload 20 GB at 50 Mbps", "how long to upload file.mov at 50 Mbps", "search Slack for 2GB at 100Mbps",
            "0GB at 1Mbps", "5 GB at -2 Mbps", "100 GB at 0 MB/s", "5 h at 10 MB", "5 GB at 10 MB/s in GB",
            "how big is 1 GB at 10 Mbps", "how long to upload 2 hr at 1 Gbps", "2 min at 12 Mbps in seconds",
            "1 GB at 1 Mbps and open Photos", "how big is 3.5 GBP at 1 Mbps", "3h at 20km/h", "3 GB at 4 fps",
            "", "3", "6.3", "2,023", "3e14", "12:55", "12:30pm", "12/10/2025", "2026-12-13",
            "2020-2025", "555-1234", "(408) 555-1234", "+1 (408) 555-1234", "+14155552671",
            "4.0.1", "6.3.mov", "1+2.png", "a file named 2+2", "open Calculator", "Calculator scientific",
            "search Slack for 20% off", "2 hours in Slack", "what is in my clipboard", "3D in Blender",
            "add 2+2 to Todoist", "ask Jev what 2+2 means", "reference frames from 2014", "2:30 meeting",
            "https://example.org/42", "1 + 2; exit()", "sqrt(2) + $(foo)", "2+2\nmore", "pow(2,3)",
            "1/", "1/0", "0/0", "1,2+3", "12,23,456+9", "2..3 + 1", "abs()", "1+(", "(2 + 3",
            "NaN + 1", "1e400 + 1", "2^1000000", "sqrt(-1)", "log(0)", "tan(90°)",
            "what percent of 0 is 5", "percentage change from 0 to 2", "split $70 between 0 people",
            "-1K to c", "10 kg to seconds", "200 mg to mL", "1 cup to grams", "1 week to kilometers",
            "10 USD to INR", "$8 + €4", "10° to miles", "4 minutes 1 hour in seconds", "1/0 cup in ml",
            "2024-01", "16:9", "3:5 at 6 pm", "4:0 at 100 wide", "0x1080 aspect ratio",
            "1.2!", "171!", "(-5)!", "rate 15 mph in Slack", "4 K in phone", "how many hours in Slack",
            "0x10", "2+0x10", "sqrt(-1)^0", "0x10 binary to decimal", "109 binary to decimal",
            "30 is 0% of what", "-100cm in feet and inches",
            String(repeating:"(", count:30) + "2+3" + String(repeating:")", count:30),
            String(repeating:"2^", count:40) + "1", String(repeating:"1+", count:200) + "1"
        ] { XCTAssertNil(Calculator.answer(text), text) }
    }
}
