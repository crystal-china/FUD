require "set"

module FUD
  class Server < HTTP::Server
    @clients = Set(IO).new
    @clients_mutex = Mutex.new

    def initialize(handlers, *, @read_timeout : Time::Span, @write_timeout : Time::Span)
      unless @read_timeout > Time::Span.zero && @write_timeout > Time::Span.zero
        raise ArgumentError.new("Socket timeouts must be positive")
      end
      super(HTTP::Server.build_middleware(handlers))
    end

    protected def dispatch(io)
      io.tcp_nodelay = true if io.is_a?(TCPSocket)
      io.read_timeout = @read_timeout if io.responds_to?(:read_timeout=)
      io.write_timeout = @write_timeout if io.responds_to?(:write_timeout=)
      @clients_mutex.synchronize { @clients << io }
      spawn do
        handle_client(io)
      ensure
        @clients_mutex.synchronize { @clients.delete(io) }
      end
    end

    def active_connections : Int32
      @clients_mutex.synchronize { @clients.size }
    end

    # Call after close; never hold the registry lock while closing a socket.
    def wait_for_shutdown(timeout : Time::Span) : Bool
      deadline = Time.instant + timeout
      while active_connections > 0 && Time.instant < deadline
        sleep 10.milliseconds
      end
      return true if active_connections == 0

      @clients_mutex.synchronize { @clients.to_a }.each do |client|
        client.close
      rescue IO::Error
      end
      cleanup_deadline = Time.instant + 1.second
      while active_connections > 0 && Time.instant < cleanup_deadline
        sleep 10.milliseconds
      end
      false
    end
  end
end
