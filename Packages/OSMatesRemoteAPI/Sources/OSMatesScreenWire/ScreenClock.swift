import Darwin

public enum ScreenClock {
    // In ms, for the age of an input: it goes on while the device sleeps.
    public static var milliseconds: Int64 { Int64(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / 1_000_000) }

    // In seconds, for pictures and sound: the clock of touches and Core Animation, which stops while the device sleeps.
    public static var seconds: Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }
}
