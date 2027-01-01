require "./spec_helper"

private class LimitedBodySource < IO
  getter reads = 0
  getter skips = 0
  getter peeks = 0

  def initialize(@source : IO, @peekable : Bool = true)
  end

  def read(slice : Bytes) : Int32
    @reads += 1
    @source.read(slice)
  end

  def peek : Bytes?
    @peeks += 1
    @source.peek if @peekable
  end

  def skip(count : Int) : Nil
    @skips += 1
    @source.skip(count)
  end

  def write(slice : Bytes) : NoReturn
    raise IO::Error.new("Read-only source")
  end
end

private class DelayedLimitedBodySource < IO::Memory
  def read(slice : Bytes) : Int32
    sleep 20.milliseconds
    super
  end

  def peek : Bytes?
    sleep 20.milliseconds
    super
  end

  def skip(count : Int) : Nil
    sleep 20.milliseconds
    super
  end
end

describe FUD::LimitedBody do
  it "forces the deadline check before accepting a completed buffered upload" do
    source = HTTP::FixedLengthContent.new(IO::Memory.new("abc"), 3)
    limited = FUD::LimitedBody.new(source, 3_i64, timeout: 10.milliseconds)
    limited.peek
    sleep 20.milliseconds

    expect_raises(IO::TimeoutError) { limited.finish! }
  end

  it "preserves the original abort without touching a previously peeked HTTP body" do
    source = LimitedBodySource.new(IO::Memory.new("abcdef"))
    limited = FUD::LimitedBody.new(HTTP::FixedLengthContent.new(source, 6), 6_i64)
    limited.peek
    calls = {source.reads, source.peeks, source.skips}
    original = ArgumentError.new("First abort")
    limited.abort(original)
    limited.abort(IO::Error.new("Later abort"))

    expect_raises(ArgumentError) { limited.read(Bytes.new(1)) }.same?(original).should be_true
    expect_raises(ArgumentError) { limited.peek }.same?(original).should be_true
    expect_raises(ArgumentError) { limited.skip(1) }.same?(original).should be_true
    expect_raises(ArgumentError) { limited.finish! }.same?(original).should be_true
    {source.reads, source.peeks, source.skips}.should eq(calls)
  end

  it "enforces the byte limit immediately on the buffered HTTP body path" do
    source = IO::Memory.new("0123456789extra")
    limited = FUD::LimitedBody.new(HTTP::FixedLengthContent.new(source, 15), 10_i64)
    limited.peek.not_nil!.size.should eq(11)
    limited.skip(10)

    expect_raises(FUD::SavedFile::TooLargeError) { limited.skip(1) }
    source.pos.should eq(11)
    expect_raises(FUD::SavedFile::TooLargeError) { limited.peek }
    expect_raises(FUD::SavedFile::TooLargeError) { limited.finish! }
    source.pos.should eq(11)
  end

  it "checks every read and every operation that needs more than the peeked buffer" do
    {"read", "peek", "skip", "read_then_peek"}.each do |operation|
      source = IO::Memory.new("ab")
      limited = FUD::LimitedBody.new(
        HTTP::FixedLengthContent.new(source, 10),
        10_i64,
        timeout: 10.milliseconds,
      )
      limited.peek

      if operation == "peek"
        limited.skip(2)
      elsif operation == "read_then_peek"
        limited.read(Bytes.new(1))
      end

      position = source.pos
      sleep 20.milliseconds

      expect_raises(IO::TimeoutError) do
        case operation
        when "read"                   then limited.read(Bytes.new(1))
        when "peek", "read_then_peek" then limited.peek
        when "skip"                   then limited.skip(3)
        end
      end

      source.pos.should eq(position)
    end
  end

  it "still checks the deadline periodically while only inspecting buffered bytes" do
    source = HTTP::FixedLengthContent.new(IO::Memory.new("a" * 512), 512)
    limited = FUD::LimitedBody.new(source, 512_i64, timeout: 10.milliseconds)
    limited.peek
    sleep 20.milliseconds

    expect_raises(IO::TimeoutError) do
      128.times { limited.peek }
    end
  end

  it "checks the deadline before starting the next chunk after consuming a peeked chunk" do
    source = IO::Memory.new("1\r\na\r\n1\r\nb\r\n0\r\n\r\n")
    limited = FUD::LimitedBody.new(
      HTTP::ChunkedContent.new(source),
      10_i64,
      timeout: 10.milliseconds,
    )
    String.new(limited.peek.not_nil!).should eq("a")
    limited.skip(1)
    position = source.pos
    sleep 20.milliseconds

    expect_raises(IO::TimeoutError) { limited.peek }
    source.pos.should eq(position)
  end

  it "retains post-operation deadline checks for unknown potentially blocking IO" do
    {"read", "peek", "skip"}.each do |operation|
      limited = FUD::LimitedBody.new(
        DelayedLimitedBodySource.new("abc"),
        3_i64,
        timeout: 10.milliseconds,
      )

      expect_raises(IO::TimeoutError) do
        case operation
        when "read" then limited.read(Bytes.new(1))
        when "peek" then limited.peek
        when "skip" then limited.skip(1)
        end
      end
    end
  end

  it "checks the deadline on read, peek and skip without accessing the source" do
    source = LimitedBodySource.new(IO::Memory.new("unread"))
    limited = FUD::LimitedBody.new(source, 10_i64, timeout: Time::Span.zero)
    expect_raises(IO::TimeoutError) { limited.read(Bytes.new(1)) }
    expect_raises(IO::TimeoutError) { limited.peek }
    expect_raises(IO::TimeoutError) { limited.skip(1) }
    source.reads.should eq(0)
    source.peeks.should eq(0)
    source.skips.should eq(0)
  end

  it "rejects negative skips and ignores zero without consuming data or budget" do
    source = LimitedBodySource.new(IO::Memory.new("abc"))
    limited = FUD::LimitedBody.new(source, 3_i64)

    expect_raises(ArgumentError, "Negative skip count") { limited.skip(-1) }
    limited.skip(0)
    source.skips.should eq(0)
    source.reads.should eq(0)
    limited.gets_to_end.should eq("abc")
  end

  it "preserves the first abort error without accessing the underlying IO" do
    source = LimitedBodySource.new(IO::Memory.new("unread"))
    limited = FUD::LimitedBody.new(source, 10_i64)
    error = ArgumentError.new("Invalid file field")
    limited.abort(error)
    limited.abort(FUD::SavedFile::TooLargeError.new("Another failure"))

    expect_raises(ArgumentError) { limited.read(Bytes.new(1)) }.same?(error).should be_true
    expect_raises(ArgumentError) { limited.peek }.same?(error).should be_true
    expect_raises(ArgumentError) { limited.skip(1) }.same?(error).should be_true
    source.reads.should eq(0)
    source.peeks.should eq(0)
    source.skips.should eq(0)
  end

  it "counts mixed reads and skips but not repeated peeks" do
    source = IO::Memory.new("0123456789extra")
    limited = FUD::LimitedBody.new(source, 10_i64)
    2.times { limited.peek.not_nil!.size.should eq(11) }
    source.pos.should eq(0)

    limited.skip(6)
    bytes = Bytes.new(4)
    limited.read(bytes).should eq(4)
    String.new(bytes).should eq("6789")
    limited.peek.not_nil!.size.should eq(1)
    expect_raises(FUD::SavedFile::TooLargeError) { limited.skip(100) }
    source.pos.should eq(11)
    expect_raises(FUD::SavedFile::TooLargeError) { limited.peek }
    expect_raises(FUD::SavedFile::TooLargeError) { limited.skip(1) }
    expect_raises(FUD::SavedFile::TooLargeError) { limited.read(bytes) }
    source.pos.should eq(11)
  end

  it "prevents multipart ensure from reading after abort and preserves the original exception" do
    body = "--boundary\r\nContent-Disposition: form-data; name=\"file\"; filename=\"x.png\"\r\n\r\nunread\r\n--boundary--\r\n"
    source = LimitedBodySource.new(IO::Memory.new(body))
    limited = FUD::LimitedBody.new(source, body.bytesize.to_i64)
    failure = ArgumentError.new("Rejected part")
    calls = {0, 0, 0}

    raised = expect_raises(ArgumentError) do
      HTTP::FormData.parse(limited, "boundary") do |part|
        limited.abort(failure)
        calls = {source.reads, source.peeks, source.skips}

        raise failure
      end
    end

    raised.same?(failure).should be_true
    {source.reads, source.peeks, source.skips}.should eq(calls)
  end

  it "distinguishes actual EOF at the limit from excess data" do
    limited = FUD::LimitedBody.new(IO::Memory.new("0123456789"), 10_i64)
    limited.skip(10)
    limited.peek.not_nil!.should be_empty
    limited.gets_to_end.should eq("")
  end

  it "keeps delimited reads on the underlying peek and skip fast path" do
    content = "x" * (64 * 1024)
    source = LimitedBodySource.new(IO::Memory.new(content + "ENDtail"))
    limited = FUD::LimitedBody.new(source, (content.bytesize + 7).to_i64)
    delimited = IO::Delimited.new(limited, "END")
    output = IO::Memory.new

    IO.copy(delimited, output)

    output.to_s.should eq(content)
    source.reads.should eq(0)
    source.skips.should be > 0
    limited.gets_to_end.should eq("tail")
  end

  it "still enforces the limit when the source cannot peek" do
    source = IO::Memory.new("0123456789extra")
    limited = FUD::LimitedBody.new(LimitedBodySource.new(source, peekable: false), 10_i64)
    limited.peek.should be_nil
    expect_raises(FUD::SavedFile::TooLargeError) { limited.gets_to_end }
    source.pos.should eq(11)
  end
end
