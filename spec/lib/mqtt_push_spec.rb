require 'spec_helper'
require 'mqtt_push'
require 'kostal_record'

describe MqttPush do
  let(:logger) { double('Logger', info: nil, error: nil) }
  let(:config) do
    build_config(
      logger:,
      output: 'mqtt',
      mqtt_host: 'mqtt',
      mqtt_port: 1883,
      mqtt_topic_prefix: 'kostal',
      mqtt_retain: false,
      mqtt_max_retries: 2,
    )
  end
  let(:queue) { instance_double(Queue) }

  subject(:mqtt_push) { described_class.new(config:, queue:, retry_sleep: 0) }

  describe '#run' do
    it 'publishes record fields to mqtt topics' do
      record = KostalRecord.new(1, measure_time: 1_700_000_000, ac_output_power: 1234.0, status: 2)
      client = instance_double(MQTT::Client, publish: true)

      allow(queue).to receive(:closed?).and_return(false, true)
      allow(queue).to receive(:pop).and_return(record)
      allow(MQTT::Client).to receive(:connect).and_yield(client)

      mqtt_push.run

      expect(client).to have_received(:publish).with('kostal/measure_time', '1700000000', false)
      expect(client).to have_received(:publish).with('kostal/ac_output_power', '1234.0', false)
      expect(client).to have_received(:publish).with('kostal/status', '2', false)
    end

    context 'when the connection fails' do
      let(:queue) { Queue.new }
      let(:client) { instance_double(MQTT::Client, publish: true) }

      before do
        2.times { |i| queue << KostalRecord.new(i + 1, measure_time: i + 1) }
        queue.close
        allow(queue).to receive(:closed?) { queue.empty? }
      end

      it 'retries the same record and keeps the order' do
        # Two failures per record: the counter must be reset after a success
        errors = [MQTT::ProtocolException, Errno::ECONNREFUSED, nil, MQTT::NotConnectedException, SocketError, nil]
        allow(MQTT::Client).to receive(:connect) do |**, &block|
          error = errors.shift
          raise error if error

          block.call(client)
        end

        mqtt_push.run

        expect(client).to have_received(:publish).with('kostal/measure_time', '1', false).ordered
        expect(client).to have_received(:publish).with('kostal/measure_time', '2', false).ordered
      end

      it 'gives up once the retries are exhausted' do
        allow(MQTT::Client).to receive(:connect).and_raise(MQTT::ProtocolException)

        expect { mqtt_push.run }.to raise_error(MqttPush::RetriesExhausted, /after 2 failed retries/)
        expect(MQTT::Client).to have_received(:connect).exactly(3).times
      end
    end
  end

  describe '#ready?' do
    it 'returns false on MQTT protocol errors' do
      allow(MQTT::Client).to receive(:connect).and_raise(MQTT::ProtocolException)

      expect(mqtt_push.ready?).to be(false)
    end
  end
end
