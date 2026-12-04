# frozen_string_literal: true

require "test_helper"
require "monitor"

class Ractor::TestDispatch < Minitest::Test
  class UnshareableError < StandardError
    include MonitorMixin
  end

  def test_that_it_has_a_version_number
    refute_nil ::Ractor::Dispatch::VERSION
  end

  def test_run
    executor = Ractor::Dispatch::Executor.new

    r = Ractor.new(executor) do |ex|
      ex.run { 1 + 1 }
    end

    assert_equal 2, r.value
    executor.shutdown
  end

  def test_submit
    executor = Ractor::Dispatch::Executor.new

    r = Ractor.new(executor) do |ex|
      future = ex.submit { 1 + 1 }
      future.value
    end

    assert_equal 2, r.value
    executor.shutdown
  end

  def test_error_propagation
    executor = Ractor::Dispatch::Executor.new

    r = Ractor.new(executor) do |ex|
      ex.run { raise "oops" }
    rescue => e
      e
    end

    e = r.value
    assert_kind_of RuntimeError, e
    assert_equal "oops", e.message
    executor.shutdown
  end

  def test_future_value_twice
    executor = Ractor::Dispatch::Executor.new

    r = Ractor.new(executor) do |ex|
      future = ex.submit { 1 + 1 }
      [future.value, future.value]
    end

    assert_equal [2, 2], r.value
    executor.shutdown
  end

  def test_unshareable_error_propagation
    executor = Ractor::Dispatch::Executor.new
    port = Ractor::Port.new

    r = Ractor.new(executor, port) do |ex, port|
      ex.run do
        raise UnshareableError, "oops"
      rescue => e
        port << e.backtrace.map(&:to_s)
        raise
      end
    rescue => e
      e
    end

    expected_backtrace = port.receive

    e = r.value
    assert_kind_of Ractor::Dispatch::Error, e
    assert_equal Ractor::Error, e.details[:class]
    assert_equal "can not copy Monitor object.", e.details[:message]
    assert_equal UnshareableError, e.details[:cause][:class]
    assert_equal "oops", e.details[:cause][:message]
    assert_equal expected_backtrace, e.details[:cause][:backtrace]
    executor.shutdown
  end

  def test_non_standard_error_propagation
    executor = Ractor::Dispatch::Executor.new

    r = Ractor.new(executor) do |ex|
      ex.run { raise Exception, "oops" }
    rescue Exception => e
      e
    end

    e = value_within(r)
    assert_instance_of Exception, e
    assert_equal "oops", e.message

    r = Ractor.new(executor) { |ex| ex.run { 1 + 1 } }
    assert_equal 2, value_within(r)
    executor.shutdown
  end

  def test_caller_exits_before_reply
    executor = Ractor::Dispatch::Executor.new
    gate = Ractor::Port.new

    r = Ractor.new(executor, gate) do |ex, gate|
      ex.submit { gate.receive }
      nil
    end
    r.join # the caller is gone, and its reply port closed with it
    gate << :go

    r = Ractor.new(executor) { |ex| ex.run { 1 + 1 } }
    assert_equal 2, value_within(r)
    executor.shutdown
  end

  def test_main
    r = Ractor.new do
      Ractor::Dispatch.main.run { Ractor.main? }
    end

    assert_equal true, r.value
  end

  def test_main_executor_is_replaced_after_fork
    read, write = IO.pipe

    pid = fork do
      read.close
      result = Ractor.new do
        Ractor::Dispatch.main.run { 1 + 1 }
      end.value
      Marshal.dump(result, write)
      exit!(0)
    end

    write.close
    assert read.wait_readable(10), "forked child did not dispatch to the main executor"
    assert_equal 2, Marshal.load(read)
    assert_equal 2, Ractor::Dispatch.main.run { 1 + 1 } # parent executor unaffected
  ensure
    if pid
      begin
        Process.kill(:KILL, pid)
      rescue Errno::ESRCH
      end
      Process.waitpid(pid)
    end
  end

  private

  # A dead executor leaves callers waiting forever; fail instead of hanging.
  def value_within(ractor, seconds = 5)
    thread = Thread.new { ractor.value }
    assert thread.join(seconds), "timed out waiting for #{ractor.inspect}"
    thread.value
  end
end
