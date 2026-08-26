# Invalid: raises at eval time, so the loader must surface file + line.
raise "boom at load time"
