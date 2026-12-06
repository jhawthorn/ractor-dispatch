# frozen_string_literal: true

class Ractor
  module Dispatch
    class Unsupported < StandardError; end

    class Executor
      def initialize
        @port =
          begin
            Ractor::Port.new
          rescue NameError
            raise Unsupported, "Ractor-dispatch requires Ractor::Port (Ruby 4.0+)"
          end

        Thread.new do
          loop do
            callable, reply_port = @port.receive
            begin
              result = callable.call
              reply(reply_port, [:ok, result])
            rescue Exception => e
              reply(reply_port, [:error, e])
            end
          rescue Ractor::Error => e
            reply(reply_port, [:error, Ractor::Dispatch::Error.new("Executor encountered a problem", details: serialize_error(e))])
          end
        rescue Ractor::ClosedError
          # port closed via shutdown
        end

        Ractor.make_shareable(self)
      end

      def submit(&block)
        callable = Ractor.shareable_proc(&block)
        reply_port = Ractor::Port.new
        @port << [callable, reply_port]
        Future.new(reply_port)
      end

      def run(&block)
        submit(&block).value
      end

      def shutdown
        @port.close
      end

      private

      # Ractor::ClosedError is a StopIteration, so letting it escape would
      # end the loop above and leave every later caller waiting forever.
      def reply(port, message)
        port << message
      rescue Ractor::ClosedError
        # caller went away, discard
      end

      def serialize_error(error)
        {
          class: error.class,
          message: error.message&.to_s,
          backtrace: error.backtrace&.map(&:to_s),
          cause: error.cause && serialize_error(error.cause)
        }
      end
    end
  end
end
