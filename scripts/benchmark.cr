require "http/client"

private def consume(response, buffer)
  total = 0_i64
  while (count = response.body_io.read(buffer)) > 0
    total += count
  end
  total
end

# Run against a separate release server, not an in-process handler benchmark.
base = URI.parse(ARGV[0]? || "http://127.0.0.1:8080")
path = ARGV[1]? || abort("Usage: benchmark URL DOWNLOAD_PATH [UPLOAD_FILE]")
upload_file = ARGV[2]?
count = ENV.fetch("REQUESTS", "200").to_i
concurrency = ENV.fetch("CONCURRENCY", "4").to_i
abort "REQUESTS and CONCURRENCY must be positive" unless count > 0 && concurrency > 0
results = Channel({Float64, Int64, Bool}).new(concurrency)
started = Time.instant

concurrency.times do |worker|
  spawn do
    client = HTTP::Client.new(base)
    buffer = Bytes.new(16 * 1024)
    client.read_timeout = 30.seconds
    client.write_timeout = 30.seconds
    worker.step(to: count - 1, by: concurrency) do |index|
      before = Time.instant
      bytes = 0_i64
      success = false
      begin
        if upload_file && index % 5 == 0
          reader, writer = IO.pipe
          spawn do
            writer << "--fud-bench\r\nContent-Disposition: form-data; name=\"file\"; filename=\"sample\"\r\n\r\n"
            File.open(upload_file) { |file| IO.copy(file, writer) }
            writer << "\r\n--fud-bench--\r\n"
          rescue IO::Error
          ensure
            writer.close
          end
          begin
            headers = HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=fud-bench"}
            client.exec("POST", "/upload", headers: headers, body: reader) do |response|
              bytes = consume(response, buffer)
              success = response.status_code == 201
            end
          ensure
            reader.close
          end
        else
          client.exec("GET", path) do |response|
            bytes = consume(response, buffer)
            success = response.status_code == 200
          end
        end
      rescue IO::Error
        client.close
      end
      results.send({(Time.instant - before).total_milliseconds, bytes, success})
    end
  ensure
    client.try(&.close)
  end
end

latencies = [] of Float64
bytes = 0_i64
errors = 0
count.times do
  latency, received, success = results.receive
  latencies << latency
  bytes += received
  errors += 1 unless success
end
elapsed = (Time.instant - started).total_seconds
latencies.sort!
puts "requests=#{count} concurrency=#{concurrency} seconds=#{elapsed.round(3)} errors=#{errors}"
puts "requests_per_second=#{(count / elapsed).round(2)} received_mib=#{(bytes / 1048576.0).round(2)}"
puts "p95_ms=#{latencies[((count - 1) * 0.95).to_i].round(2)} p99_ms=#{latencies[((count - 1) * 0.99).to_i].round(2)}"
puts "mode=#{upload_file ? "mixed (one upload per five requests)" : "download"}"
