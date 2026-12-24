require 'spec_helper'
require 'loop'

describe Loop do
  let(:logger) { double('Logger', info: nil, error: nil) }
  let(:config) { build_config(interval: 1, logger:) }
  let(:record) { instance_double(KostalRecord) }
  let(:kostal_pull) { instance_double(KostalPull, next: record, count: 1) }
  let(:push_target) { instance_double(InfluxPush, ready?: true, run: true) }
  let(:loop_instance) { described_class.new(config:, max_count: 1, max_wait: 0) }

  before do
    allow(loop_instance).to receive(:kostal_pull).and_return(kostal_pull)
    allow(loop_instance).to receive(:push_target).and_return(push_target)
  end

  describe '#start' do
    it 'returns when output target is not ready' do
      allow(push_target).to receive(:ready?).and_return(false)
      allow(loop_instance).to receive(:sleep)

      loop_instance.start

      expect(kostal_pull).not_to have_received(:next)
    end

    it 'runs pull and push loops when output target is ready' do
      loop_instance.start

      expect(kostal_pull).to have_received(:next).once
      expect(push_target).to have_received(:run).once
      expect(loop_instance.queue.closed?).to be(true)
    end

    it 'stops when the push target gives up, even with records left in the queue' do
      allow(loop_instance).to receive(:max_count).and_return(nil)
      allow(kostal_pull).to receive(:next) { loop_instance.queue << record }
      allow(push_target).to receive(:run).and_raise(MqttPush::RetriesExhausted, 'Giving up')

      Timeout.timeout(5) { loop_instance.start }

      expect(logger).to have_received(:error).with('Giving up')
      expect(loop_instance.queue.closed?).to be(true)
    end

    context 'when pulling fails' do
      let(:config) { build_config(interval: 1, max_retries: 2, logger:) }

      before { allow(loop_instance).to receive(:sleep) }

      it 'retries and continues after a successful pull' do
        # Two failures, a success (which resets the counter), then two more failures
        results = [:fail, :fail, :ok, :fail, :fail, :ok]
        count = 0
        allow(kostal_pull).to receive(:count) { count }
        allow(kostal_pull).to receive(:next) do
          raise Errno::ECONNREFUSED if results.shift == :fail

          count += 1
        end
        allow(loop_instance).to receive(:max_count).and_return(2)

        loop_instance.start

        expect(kostal_pull).to have_received(:next).exactly(6).times
        expect(logger).not_to have_received(:error).with(/Giving up/)
      end

      it 'gives up once the retries are exhausted' do
        allow(kostal_pull).to receive(:count).and_return(0)
        allow(kostal_pull).to receive(:next).and_raise(Net::OpenTimeout)

        loop_instance.start

        expect(kostal_pull).to have_received(:next).exactly(3).times
        expect(logger).to have_received(:error).with(/Giving up after 2 failed retries/)
      end
    end
  end
end
