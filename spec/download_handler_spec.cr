require "./spec_helper"

private record DownloadSize, size : Int64

private class DownloadLengthProbe < FUD::DownloadHandler
  def send_file(context, source, *, size : Int64, range : String? = nil)
    info = DownloadSize.new(size)

    if range
      serve_file_range(context, source, range, info)
    else
      serve_file_full(context, source, info)
    end
  end
end

private def download_context(method = "GET")
  HTTP::Server::Context.new(
    HTTP::Request.new(method, "/files/sample.bin"),
    HTTP::Server::Response.new(IO::Memory.new),
  )
end

describe FUD::DownloadHandler do
  it "limits full downloads to the declared length when a file grows" do
    handler = DownloadLengthProbe.new(".", download_prefix: "/files")
    source = IO::Memory.new("abcdefgh-more")
    context = download_context

    handler.send_file(context, source, size: 8_i64)

    source.pos.should eq(8)
    context.response.status_code.should eq(200)
    context.response.content_length.should eq(8)
    context.response.headers["Connection"]?.should_not eq("close")
  end

  it "raises an ordinary EOF error without rewriting headers for a shortened full download" do
    handler = DownloadLengthProbe.new(".", download_prefix: "/files")
    source = IO::Memory.new("abc")
    context = download_context
    context.response.headers["Connection"] = "keep-alive"

    expect_raises(IO::EOFError, "Download file ended before the declared length") do
      handler.send_file(context, source, size: 8_i64)
    end

    context.response.content_length.should eq(8)
    context.response.headers["Connection"].should eq("keep-alive")
  end

  it "limits closed, open and suffix ranges without disabling successful connection reuse" do
    handler = DownloadLengthProbe.new(".", download_prefix: "/files")

    {
      {"bytes=1-3", 3_i64, 4_i64, "bytes 1-3/8"},
      {"bytes=4-", 4_i64, 8_i64, "bytes 4-7/8"},
      {"bytes=-3", 3_i64, 8_i64, "bytes 5-7/8"},
    }.each do |range, length, position, content_range|
      source = IO::Memory.new("abcdefgh-more")
      context = download_context

      handler.send_file(context, source, size: 8_i64, range: range)

      source.pos.should eq(position)
      context.response.status_code.should eq(206)
      context.response.content_length.should eq(length)
      context.response.headers["Content-Range"].should eq(content_range)
      context.response.headers["Connection"]?.should_not eq("close")
    end
  end

  it "raises an ordinary EOF error without rewriting headers for a shortened range" do
    handler = DownloadLengthProbe.new(".", download_prefix: "/files")

    {"bytes=1-6", "bytes=4-", "bytes=-3"}.each do |range|
      source = IO::Memory.new("abcdef")
      context = download_context
      context.response.headers["Connection"] = "keep-alive"

      expect_raises(IO::EOFError, "Download file ended before the declared length") do
        handler.send_file(context, source, size: 8_i64, range: range)
      end

      context.response.status_code.should eq(206)
      context.response.headers["Connection"].should eq("keep-alive")
    end
  end

  it "does not read file content in standard-library range fallback branches" do
    handler = DownloadLengthProbe.new(".", download_prefix: "/files")

    {
      {"items=0-1", 8_i64, 416},
      {"bytes=invalid", 8_i64, 400},
      {"bytes=8-9", 8_i64, 416},
      {"bytes=-1", 0_i64, 200},
      {"bytes=0-0", 0_i64, 416},
    }.each do |range, size, status|
      source = IO::Memory.new("must not be read")
      context = download_context

      handler.send_file(
        context,
        source,
        size: size,
        range: range,
      )

      source.pos.should eq(0)
      context.response.status_code.should eq(status)
    end
  end

  it "still answers HEAD without reading the file" do
    handler = DownloadLengthProbe.new(".", download_prefix: "/files")
    source = IO::Memory.new("abc")
    context = download_context("HEAD")

    handler.send_file(context, source, size: 8_i64)

    source.pos.should eq(0)
    context.response.status_code.should eq(200)
    context.response.content_length.should eq(8)
  end
end
