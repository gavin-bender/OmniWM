// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

extension ShellDataFeed {
    func setHomelabHost(_ host: String?) {
        guard homelabHost != host else { return }
        homelabHost = host
        stopHomelabMonitoring()
        updateHomelabMonitoring()
        publish()
    }

    func updateHomelabMonitoring() {
        guard started, !paused, demands(.homelab), let host = homelabHost, !host.isEmpty else {
            stopHomelabMonitoring()
            return
        }
        guard homelabTask == nil else { return }
        guard ShellHomelabSampler.validHost(host) else {
            data.homelab = .init(status: .unavailable)
            return
        }
        data.homelab = .init(status: .connecting)
        homelabTask = Task { [weak self] in
            var cpuLoad = ShellHomelabCPULoad()
            while !Task.isCancelled {
                var sample = await ShellHomelabSampler.sample(host: host)
                guard !Task.isCancelled, self != nil else { return }
                sample.sustainedCPUSeconds = cpuLoad.update(sample.cpu, at: .now)
                if let self, data.homelab != sample {
                    data.homelab = sample
                    publish()
                }
                let delay = sample.status == .available ? 10 : 20
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }

    private func stopHomelabMonitoring() {
        homelabTask?.cancel()
        homelabTask = nil
        data.homelab = nil
    }
}
