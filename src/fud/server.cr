require "set"
require "sync/exclusive"

module FUD
  class Server < HTTP::Server
    @clients : Sync::Exclusive(Set(IO)) = Sync::Exclusive.new(Set(IO).new)

    def initialize(handlers, *, @read_timeout : Time::Span, @write_timeout : Time::Span)
      unless @read_timeout > Time::Span.zero && @write_timeout > Time::Span.zero
        raise ArgumentError.new("Socket timeouts must be positive")
      end
      super(HTTP::Server.build_middleware(handlers))
    end

    protected def dispatch(io)
      # 避免小响应等待 TCP 合并发送；HTTP 的用户态缓冲保持不变。
      io.tcp_nodelay = true if io.is_a?(TCPSocket)
      io.read_timeout = @read_timeout if io.responds_to?(:read_timeout=)
      io.write_timeout = @write_timeout if io.responds_to?(:write_timeout=)

      @clients.lock(&.add(io))

      spawn do
        handle_client(io)
      ensure
        @clients.lock(&.delete(io))
      end
    end

    # 先调用 close 并等待 listen 返回，再等待现有连接退出。
    # 关闭连接时不持有集合锁。
    def wait_for_shutdown(timeout : Time::Span) : Bool
      raise ArgumentError.new("Server must be closed first") unless closed?

      deadline = Time.instant + timeout

      wait_for_connections_to_close(until: deadline)

      return true if @clients.lock(&.empty?)

      # 否则，强制关闭连接
      @clients.lock(&.to_a).each do |client|
        client.close
      rescue IO::Error
      end

      cleanup_deadline = Time.instant + 1.second

      wait_for_connections_to_close(until: cleanup_deadline)

      false
    end

    private def wait_for_connections_to_close(*, until deadline : Time::Instant) : Nil
      while @clients.lock(&.size) > 0 && Time.instant < deadline
        sleep 10.milliseconds
      end
    end
  end
end
