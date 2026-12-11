# baseline vs hib-vc-entitykey


Setup check: the runs differ only in the variant's Hibernate source.

## Setup

| | A: baseline | B: hib-vc-entitykey |
| --- | --- | --- |
| hibernate | 8.0.0.CR1-baseline (8.0.0.CR1 @ aaaa000000) | 8.0.0.CR1-hib-vc-entitykey (topic.vc-entitykey @ bbbb000000) |
| valueClasses |  | org.hibernate.engine.spi.EntityKey |
| quarkus | 3f2c1ab000 | 3f2c1ab000 |
| preview | lib true, app true, run true | lib true, app true, run true |
| jdk | openjdk version "28-internal" | openjdk version "28-internal" |
| harness | b972b0b000 (topic.mw-valhalla-reorg) | b972b0b000 (topic.mw-valhalla-reorg) |

## Throughput and RSS

Mean over runs, min–max in brackets. Spread `within`: the ranges overlap, so the difference is not measured; `outside`: they do not; `n<2`: too few runs to tell.

| Metric | A | B | Δ | Δ % | Spread |
| --- | ---: | ---: | ---: | ---: | --- |
| Throughput (req/s) | 15,250.0 (15,100.0–15,400.0) | 15,483.3 (15,350.0–15,600.0) | +233.3 | +1.5% | within |
| RSS after load (MiB) | 382.0 (380.0–384.0) | 371.0 (370.0–372.0) | -11.0 | -2.9% | outside |
| RSS at startup (MiB) | 101.5 (101.0–102.0) | 100.1 (99.8–100.5) | -1.4 | -1.4% | outside |
| RSS after first request (MiB) | 140.5 (140.0–141.0) | 138.8 (138.0–139.5) | -1.7 | -1.2% | outside |
| Time to first request (ms) | 305.0 (300.0–310.0) | 308.7 (306.0–312.0) | +3.7 | +1.2% | within |
| Throughput density (req/s per MiB) | 39.9 (39.7–40.1) | 41.7 (41.3–42.1) | +1.8 | +4.5% | outside |
| Request timeouts (count) | 0.0 (0.0–0.0) | 0.0 (0.0–0.0) | 0.0 |  | within |
| App errors (count) | 0.0 (0.0–0.0) | 0.0 (0.0–0.0) | 0.0 |  | within |

## Runs

| Side | Run | Minutes | Requests | Throughput (req/s) | RSS after load (MiB) |
| --- | --- | ---: | ---: | ---: | ---: |
| A | 20261211-1000-baseline-perf-1 | 5.2 | 2,253,000 | 15,100.0 | 380.0 |
| A | 20261211-1000-baseline-perf-2 | 5.2 | 2,262,000 | 15,400.0 | 384.0 |
| A | 20261211-1000-baseline-perf-3 | 5.2 | 2,257,500 | 15,250.0 | 382.0 |
| B | 20261211-1000-hib-vc-entitykey-perf-1 | 5.2 | 2,260,500 | 15,350.0 | 372.0 |
| B | 20261211-1000-hib-vc-entitykey-perf-2 | 5.2 | 2,265,000 | 15,500.0 | 370.0 |
| B | 20261211-1000-hib-vc-entitykey-perf-3 | 5.2 | 2,268,000 | 15,600.0 | 371.0 |
