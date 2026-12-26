# frozen_string_literal: true

require "etc"

module SuperSlim
  # Maps items in forked processes, one per core, and returns the results in item order. Below
  # minimum_per_process items per process, forking costs more than it saves, and the map stays in this process.
  module Parallel
    module_function

    def map(items, minimum_per_process: 100, max_processes: nil, &block)
      process_count = [Etc.nprocessors, items.size / minimum_per_process].min
      process_count = [process_count, max_processes].min if max_processes
      return items.map(&block) if process_count < 2 || !Process.respond_to?(:fork)

      # Dealt like cards: neighbouring templates, as heavy as each other, would load one process with all of them.
      slices = Array.new(process_count) { |process_index| items.values_at(*process_index.step(items.size - 1, process_count)) }
      workers = slices.map do |slice|
        reader, writer = IO.pipe
        pid = fork do
          reader.close
          writer.binmode.write(dump { slice.map(&block) })
          exit!(0)
        end
        writer.close
        [pid, reader]
      end
      results_per_process = workers.map { |pid, reader| receive(pid, reader) }
      results_per_process.each { |results| raise results if results.is_a?(Exception) }
      # The first slice is the longest: zip pads the others with nils past the last item.
      results_in_item_order = results_per_process.first.zip(*results_per_process.drop(1))
      results_in_item_order.flatten!(1)
      results_in_item_order.first(items.size)
    ensure
      workers&.each do |pid, reader|
        reader.close unless reader.closed?
        Process.wait(pid)
      rescue Errno::ECHILD # already reaped by receive
      end
    end

    # A result or an exception Marshal cannot dump (a Proc, an IO) is sent as a RuntimeError naming it.
    def dump
      Marshal.dump(yield)
    rescue Exception => exception # rubocop:disable Lint/RescueException -- re-raised by the parent
      begin
        Marshal.dump(exception)
      rescue TypeError
        Marshal.dump(RuntimeError.new("#{exception.class}: #{exception.message}"))
      end
    end

    def receive(pid, reader)
      payload = reader.binmode.read
      reader.close
      Process.wait(pid)
      raise Error, "Worker #{pid} died: #{$?}" unless $?.success? && !payload.empty?

      Marshal.load(payload) # rubocop:disable Security/MarshalLoad -- written by our own child
    end
  end
end
