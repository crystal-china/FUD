require "./spec_helper"

private class PausedShutdownDownload < IO
  @paused = false

  def initialize(@source : IO, @started : Channel(Int32), @release : Channel(Nil))
  end

  def read(slice : Bytes) : NoReturn
    raise IO::Error.new("Write-only download response")
  end

  def write(slice : Bytes) : Nil
    @source.write(slice)

    if !@paused && !slice.empty?
      @paused = true
      @source.flush
      @started.send(slice.size)
      @release.receive?
    end
  end

  def flush : Nil
    @source.flush
  end

  def close : Nil
    @source.close
  end

  def closed? : Bool
    @source.closed?
  end
end

private class ParallelShutdownObserver
  include HTTP::Handler

  getter started = Channel(UInt64).new(1)
  getter finished = Channel(Nil).new(1)
  getter download_started = Channel(Int32).new(1)
  @download_release = Channel(Nil).new

  def call(context) : Nil
    @started.send(Thread.current.object_id)

    if context.request.method == "GET"
      context.response.output = PausedShutdownDownload.new(
        context.response.output,
        @download_started,
        @download_release,
      )
    end

    call_next(context)
  ensure
    @finished.send(nil)
  end

  def resume_download : Nil
    @download_release.close
  end
end

private class ParallelShutdownFixture
  getter directory : String
  getter server : FUD::Server
  getter address : Socket::IPAddress
  getter observer : ParallelShutdownObserver
  @upload : FUD::UploadHandler
  @listen_finished = Channel(Nil).new(1)
  @listen_returned = false

  def initialize
    @directory = File.tempname("fud-parallel-shutdown")
    {"files", "tmp"}.each do |name|
      Dir.mkdir_p(File.join(@directory, name))
    end

    @observer = ParallelShutdownObserver.new
    @upload = FUD::UploadHandler.new(
      @directory,
      url_prefix: "/files",
      max_size: 16_384_i64,
      max_uploads: 1,
    )
    download = FUD::DownloadHandler.new(
      File.join(@directory, "files"),
      url_prefix: "/files",
    )
    @server = FUD::Server.new(
      [@observer, @upload, download] of HTTP::Handler,
      read_timeout: 2.seconds,
      write_timeout: 1.second,
    )
    @address = @server.bind_tcp(
      "127.0.0.1",
      0,
    )
    context = Fiber::ExecutionContext::Parallel.new(
      "shutdown-request-workers",
      2,
    )

    context.spawn do
      @server.listen
    ensure
      @listen_finished.send(nil)
    end
  end

  def stop_accepting : Nil
    @server.close unless @server.closed?

    if !@listen_returned
      @listen_finished.receive
      @listen_returned = true
    end
  end

  def retry_status(body : String) : Int32
    request = HTTP::Request.new(
      "POST",
      "/upload",
      HTTP::Headers{
        "Content-Type"   => "multipart/form-data; boundary=b",
        "Content-Length" => body.bytesize.to_s,
      },
      IO::Memory.new(body),
    )
    response = HTTP::Server::Response.new(IO::Memory.new)
    context = HTTP::Server::Context.new(
      request,
      response,
    )

    @upload.call(context)
    response.status_code
  end

  def close : Nil
    @observer.resume_download
    stop_accepting
    @server.wait_for_shutdown(10.milliseconds)
    FileUtils.rm_r(@directory)
  end
end

private class ParallelShutdownCloser
  getter thread : UInt64
  @result = Channel(Bool | Exception).new(1)
  @context : Fiber::ExecutionContext::Isolated

  def initialize(server : FUD::Server, timeout : Time::Span)
    started = Channel(UInt64).new(1)
    @context = Fiber::ExecutionContext::Isolated.new("shutdown-closer") do
      started.send(Thread.current.object_id)
      @result.send(server.wait_for_shutdown(timeout))
    rescue ex
      @result.send(ex)
    end
    @thread = started.receive
  end

  def result : Bool
    value = select
            when received = @result.receive
              received
            when timeout(4.seconds)
              raise "Shutdown did not finish"
            end
    @context.wait

    raise value if value.is_a?(Exception)

    value
  end
end

private def with_parallel_shutdown_upload(&)
  fixture = ParallelShutdownFixture.new
  socket = TCPSocket.new(
    fixture.address.address,
    fixture.address.port,
  )
  socket.read_timeout = 2.seconds
  prefix = "--b\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.png\"\r\n\r\n"
  image = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0d" + "x" * 4096
  ending = "\r\n--b--\r\n"
  body = prefix + image + ending

  socket << "POST /upload HTTP/1.1\r\nHost: localhost\r\nContent-Type: multipart/form-data; boundary=b\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n"
  socket << prefix << image
  socket.flush

  request_thread = select
                   when thread = fixture.observer.started.receive
                     thread
                   when timeout(2.seconds)
                     raise "Request did not start"
                   end
  deadline = Time.instant + 1.second

  while Dir.children(File.join(fixture.directory, "tmp")).empty? && Time.instant < deadline
    sleep 1.millisecond
  end

  Dir.children(File.join(fixture.directory, "tmp")).size.should eq(1)
  fixture.stop_accepting

  yield fixture, socket, request_thread, body, ending
ensure
  socket.try(&.close)
  fixture.try(&.close)
end

describe "parallel connection shutdown" do
  it "finishes a partially sent download during the shutdown grace period" do
    fixture = ParallelShutdownFixture.new
    content = "download segment\n" * 16_384
    File.write(
      File.join(fixture.directory, "files", "sample.txt"),
      content,
    )
    socket = TCPSocket.new(
      fixture.address.address,
      fixture.address.port,
    )
    socket.read_timeout = 2.seconds
    socket << "GET /files/sample.txt HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"
    socket.flush

    request_thread = fixture.observer.started.receive

    first_bytes = select
                  when count = fixture.observer.download_started.receive
                    count
                  when timeout(2.seconds)
                    raise "Download did not start"
                  end

    first_bytes.should be > 0
    first_bytes.should be < content.bytesize

    fixture.stop_accepting
    closer = ParallelShutdownCloser.new(
      fixture.server,
      1.second,
    )
    fixture.observer.resume_download
    response = HTTP::Client::Response.from_io(socket)

    response.status_code.should eq(200)
    response.body.should eq(content)
    socket.read_byte.should be_nil
    closer.thread.should_not eq(request_thread)
    closer.result.should be_true
    fixture.observer.finished.receive
  ensure
    fixture.try(&.observer.resume_download)
    socket.try(&.close)
    fixture.try(&.close)
  end

  it "wakes an upload blocked on another thread and returns its upload slot" do
    with_parallel_shutdown_upload do |fixture, socket, request_thread, body|
      closer = ParallelShutdownCloser.new(
        fixture.server,
        10.milliseconds,
      )

      closer.thread.should_not eq(request_thread)
      closer.result.should be_false
      socket.read_byte.should be_nil
      fixture.server.wait_for_shutdown(10.milliseconds).should be_true
      fixture.observer.finished.receive
      Dir.children(File.join(fixture.directory, "tmp")).should be_empty
      Dir.glob(File.join(fixture.directory, "files", "**", "*.png")).should be_empty
      fixture.retry_status(body).should eq(201)
    end
  end

  it "lets a request complete naturally while another thread waits for shutdown" do
    with_parallel_shutdown_upload do |fixture, socket, request_thread, _, ending|
      closer = ParallelShutdownCloser.new(
        fixture.server,
        1.second,
      )
      socket << ending
      socket.flush

      HTTP::Client::Response.from_io(socket).status_code.should eq(201)
      closer.thread.should_not eq(request_thread)
      closer.result.should be_true
      fixture.observer.finished.receive
      Dir.children(File.join(fixture.directory, "tmp")).should be_empty
      Dir.glob(File.join(fixture.directory, "files", "**", "*.png")).size.should eq(1)
    end
  end

  it "allows concurrent shutdown waiters to close the same live connection" do
    with_parallel_shutdown_upload do |fixture, socket, request_thread, body|
      closers = Array.new(2) do
        ParallelShutdownCloser.new(
          fixture.server,
          10.milliseconds,
        )
      end
      results = closers.map(&.result)

      closers.each { |closer| closer.thread.should_not eq(request_thread) }
      results.should contain(false)
      socket.read_byte.should be_nil
      fixture.server.wait_for_shutdown(10.milliseconds).should be_true
      fixture.observer.finished.receive
      Dir.children(File.join(fixture.directory, "tmp")).should be_empty
      Dir.glob(File.join(fixture.directory, "files", "**", "*.png")).should be_empty
      fixture.retry_status(body).should eq(201)
    end
  end
end
