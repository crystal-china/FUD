require "./spec_helper"
require "wait_group"

private class ContendedUploadBody < IO
  @started = false

  def initialize(@source : IO, @events : Channel(Int32 | Exception), @release : Channel(Nil))
  end

  def read(slice : Bytes) : Int32
    return 0 if slice.empty?

    if !@started
      @started = true
      @events.send(0)
      @release.receive?
    end

    @source.read(slice)
  end

  def write(slice : Bytes) : NoReturn
    raise IO::Error.new("Read-only upload body")
  end
end

private def compete_for_upload_slots(handler, context, body)
  events = Channel(Int32 | Exception).new(12)
  results = Channel(Int32 | Exception).new(12)
  start = Channel(Nil).new
  release = Channel(Nil).new
  workers = WaitGroup.new

  12.times do
    workers.add

    context.spawn do
      start.receive?
      source = ContendedUploadBody.new(
        IO::Memory.new(body),
        events,
        release,
      )
      request = HTTP::Request.new(
        "POST",
        "/upload",
        HTTP::Headers{
          "Content-Type"   => "multipart/form-data; boundary=b",
          "Content-Length" => body.bytesize.to_s,
        },
        source,
      )
      response = HTTP::Server::Response.new(IO::Memory.new)

      handler.call(HTTP::Server::Context.new(request, response))
      events.send(503) if response.status_code == 503
      results.send(response.status_code)
    rescue ex
      events.send(ex)
      results.send(ex)
    ensure
      workers.done
    end
  end

  start.close

  # 暂停所有已获名额的上传，确保其余请求竞争时名额仍被占用。
  admissions = Array.new(12) do
    event = select
    when value = events.receive
      value
    when timeout(3.seconds)
      raise "Upload admission did not finish"
    end

    raise event if event.is_a?(Exception)

    event
  end

  admissions.count(0).should eq(3)
  admissions.count(503).should eq(9)
  release.close
  workers.wait
  statuses = Array.new(12) do
    result = results.receive

    raise result if result.is_a?(Exception)

    result
  end

  statuses.count(201).should eq(3)
  statuses.count(503).should eq(9)
ensure
  start.try(&.close)
  release.try(&.close)
  workers.try(&.wait)
end

describe "parallel upload publication" do
  it "does not resize the host execution context when constructing a server as a shard" do
    host = Fiber::ExecutionContext.default
    capacity = host.capacity
    directory = File.tempname("fud-shard-context")
    Dir.mkdir(directory)
    server = FUD.server(directory)

    Fiber::ExecutionContext.default.same?(host).should be_true
    host.capacity.should eq(capacity)
  ensure
    server.try(&.close)
    FileUtils.rm_r(directory) if directory && Dir.exists?(directory)
  end

  it "publishes independent complete files without sharing a transmission lock" do
    directory = File.tempname("fud-parallel")
    {"files", "tmp"}.each { |name| Dir.mkdir_p(File.join(directory, name)) }
    context = Fiber::ExecutionContext::Parallel.new("fud-spec", 2)
    results = Channel(Tuple(FUD::SavedFile, String) | Exception).new(16)
    workers = WaitGroup.new

    16.times do |index|
      workers.add

      context.spawn do
        content = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0d" + ('a'.ord + index).chr.to_s * 65_536
        saved = FUD::SavedFile.from_io(
          IO::Memory.new(content),
          directory: directory,
          max_size: 128 * 1024,
          filename: "image.png",
        )

        results.send({saved, content})
      rescue ex
        results.send(ex)
      ensure
        workers.done
      end
    end

    workers.wait
    uploads = Array.new(16) do
      result = results.receive

      raise result if result.is_a?(Exception)

      result
    end

    uploads.map { |upload, _| upload.path }.uniq.size.should eq(16)
    uploads.each do |upload, content|
      File.size(upload.path).should eq(upload.size)
      File.read(upload.path).should eq(content)
    end

    Dir.children(File.join(directory, "tmp")).should be_empty
  ensure
    workers.try(&.wait)
    FileUtils.rm_r(directory) if directory && Dir.exists?(directory)
  end

  it "admits only MAX_UPLOADS simultaneous requests across threads and reuses every slot" do
    directory = File.tempname("fud-contended-uploads")
    {"files", "tmp"}.each { |name| Dir.mkdir_p(File.join(directory, name)) }
    context = Fiber::ExecutionContext::Parallel.new(
      "upload-admission-workers",
      4,
    )
    handler = FUD::UploadHandler.new(
      directory,
      download_prefix: "/files",
      max_size: 1024_i64,
      max_uploads: 3,
    )
    image = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0d" + "x" * 128
    body = "--b\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.png\"\r\n\r\n#{image}\r\n--b--\r\n"

    2.times { compete_for_upload_slots(handler, context, body) }

    paths = Dir.glob(File.join(directory, "files", "**", "*.png"))

    paths.size.should eq(6)
    paths.each { |path| File.read(path).should eq(image) }
    Dir.children(File.join(directory, "tmp")).should be_empty
  ensure
    FileUtils.rm_r(directory) if directory && Dir.exists?(directory)
  end
end
