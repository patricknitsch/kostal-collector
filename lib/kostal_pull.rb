require 'kostal_client'
require 'kostal_metrics'
require 'kostal_record'

class KostalPull
  def initialize(config:, queue:, client: nil)
    @queue = queue
    @config = config
    @client = client || KostalClient.new(config:)
    @count = 0
  end

  attr_reader :config, :queue, :client, :count

  def next
    if config.metrics.empty?
      logger.info 'No metrics configured via KOSTAL_METRICS - skipping poll cycle.'
      return
    end

    started_at = monotonic_ms
    values_by_name = client.fetch
    response_duration = (monotonic_ms - started_at).round
    measure_time = Time.now

    fields = KostalMetrics.to_influx_fields(config.metrics, values_by_name)
    if fields.empty?
      logger.info 'No configured fields found in API response - skipping publish.'
      return
    end

    @count += 1
    record = KostalRecord.new(@count, { measure_time: measure_time.to_i, response_duration:, **fields })
    queue << record
    logger.info "Record ##{record.id} at #{measure_time} within #{response_duration} ms: " \
                "#{fields.map { |k, v| "#{k}=#{v}" }.join(', ')}"
    record
  end

  private

  def monotonic_ms
    Process.clock_gettime(Process::CLOCK_MONOTONIC, :float_millisecond)
  end

  def logger
    config.logger
  end
end
