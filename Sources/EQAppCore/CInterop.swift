/// Reads a NUL-terminated string out of a fixed-size C `char` array imported as a tuple.
func string<Tuple>(fromCCharArray tuple: Tuple) -> String {
    withUnsafeBytes(of: tuple) { bytes in
        String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
}

/// Copies a fixed-size C `float` array imported as a tuple.
func floats<Tuple>(fromCArray tuple: Tuple) -> [Float] {
    withUnsafeBytes(of: tuple) { bytes in
        Array(bytes.bindMemory(to: Float.self))
    }
}
