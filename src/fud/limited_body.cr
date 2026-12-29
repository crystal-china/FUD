module FUD
  # Bounds bytes consumed from the multipart request body,
  # including headers, boundaries, preamble and epilogue.
  class LimitedBody < IO
    @error : Exception?

    def initialize(@source : IO, @remaining : Int64, *, timeout : Time::Span = DEFAULT_UPLOAD_TIMEOUT)
      @deadline = Time.monotonic + timeout
    end

    def abort(error : Exception) : Nil
      @error ||= error
    end

    def read(slice : Bytes) : Int32
      check_readable!
      return 0 if slice.empty?

      count = @source.read(slice[0, Math.min(slice.size.to_i64, @remaining + 1).to_i])
      @remaining -= count
      check_readable!
      count
    end

    def peek : Bytes?
      check_readable!
      bytes = @source.peek
      check_readable!
      return nil unless bytes
      bytes[0, Math.min(bytes.size.to_i64, @remaining + 1).to_i]
    end

    def skip(bytes_count : Int) : Nil
      check_readable!
      raise ArgumentError.new("Negative skip count") if bytes_count < 0

      return if bytes_count == 0

      count = Math.min(bytes_count.to_i64, @remaining + 1)
      @source.skip(count)
      @remaining -= count
      check_readable!
    end

    def write(slice : Bytes) : NoReturn
      raise IO::Error.new("Read-only request body")
    end

    @[AlwaysInline]
    private def check_readable! : Nil
      if error = @error
        raise error
      end

      raise SavedFile::TooLargeError.new("Upload request is too large") if @remaining < 0
      raise IO::TimeoutError.new("Upload deadline exceeded") if Time.monotonic >= @deadline
    end
  end
end
