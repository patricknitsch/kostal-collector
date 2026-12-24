require 'forwardable'
require 'mqtt'

class MqttPush
  extend Forwardable

  class RetriesExhausted < StandardError; end

  # MQTT::Exception does not inherit from StandardError
  CONNECTION_ERRORS = [StandardError, MQTT::Exception].freeze

  def_delegators :config, :logger

  def initialize(config:, queue:, retry_sleep: 5)
    @config = config
    @queue = queue
    @retry_sleep = retry_sleep
  end

  attr_reader :config, :queue, :retry_sleep

  def ready?
    with_client { true }
  rescue *CONNECTION_ERRORS => e
    logger.error "MQTT broker not ready: #{e.class}: #{e.message}"
    false
  end

  def run
    until queue.closed?
      record = queue.pop
      push(record) if record
    end
  end

  private

  # Retries the same record, so that records are always published in order
  # and an outdated value never overwrites a newer one.
  def push(record)
    failures = 0

    begin
      with_client { |client| publish_fields(client, record.to_hash) }
      logger.info "Successfully pushed record ##{record.id} to MQTT"
    rescue *CONNECTION_ERRORS => e
      failures += 1
      log_error(record, e)
      if failures > config.mqtt_max_retries
        raise RetriesExhausted, "Giving up MQTT after #{config.mqtt_max_retries} failed retries."
      end

      logger.info "Retry #{failures}/#{config.mqtt_max_retries} in #{retry_sleep}s (#{queue.size} more records queued)"
      sleep(retry_sleep)
      retry
    end
  end

  def publish_fields(client, payload)
    measure_time = payload[:measure_time]
    publish(client, "#{config.mqtt_topic_prefix}/measure_time", measure_time)

    payload.each do |field, value|
      next if field == :measure_time || value.nil?

      publish(client, "#{config.mqtt_topic_prefix}/#{field}", value)
    end
  end

  def publish(client, topic, value)
    client.publish(topic, value.to_s, config.mqtt_retain)
  end

  def log_error(record, error)
    logger.error "Error while pushing record ##{record.id} to MQTT: #{error.class}: #{error.message}"
    logger.error "  Host:   #{config.mqtt_host}"
    logger.error "  Port:   #{config.mqtt_port}"
    logger.error "  Prefix: #{config.mqtt_topic_prefix}"
  end

  # The MQTT client reports connection errors by raising asynchronously in the
  # thread that opened the connection. Use a separate thread for each connection
  # so that a late error can't hit (and kill) the push loop.
  def with_client(&)
    Thread.new do
      Thread.current.report_on_exception = false
      connect(&)
    end.value
  end

  def connect
    MQTT::Client.connect(
      host: config.mqtt_host,
      port: config.mqtt_port,
      username: config.mqtt_username.to_s.empty? ? nil : config.mqtt_username,
      password: config.mqtt_password.to_s.empty? ? nil : config.mqtt_password,
    ) do |client|
      return yield(client)
    end
  end
end
