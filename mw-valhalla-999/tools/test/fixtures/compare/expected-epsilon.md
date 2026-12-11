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

## Allocations per request (Epsilon heap dumps)

Instances allocated between the two dumps divided by the requests in the same window (load phase only). Requests per run: A 400,000, 420,000, B 410,000, 405,000. All instances per request: A 27.6, B 21.6. Watched classes first, then the 5 largest changes of 8 classes; arrays of any length are merged.

| Class | A | B | Δ | Δ % | Spread |
| --- | ---: | ---: | ---: | ---: | --- |
| `org.hibernate.engine.spi.EntityKey` (watched) | 6.000 (6.000–6.000) | 0.100 (0.100–0.100) | -5.900 | -98.3% | outside |
| `java.lang.Integer` (watched) | 3.755 (3.700–3.810) | 3.730 (3.704–3.756) | -0.025 | -0.7% | within |
| `java.lang.Long` (watched) | 4.840 (4.800–4.881) | 4.834 (4.815–4.854) | -0.006 | -0.1% | within |
| `java.lang.Boolean` (watched) | 0 | 0 | | | not allocated |
| `byte[]` | 1.988 (1.976–2.000) | 1.982 (1.976–1.988) | -0.006 | -0.3% | within |
| `java.lang.Object[]` | 1.002 (1.002–1.003) | 1.002 (1.002–1.002) | +0.000 | +0.0% | within |
| `java.lang.String` | 0.000 (0.000–0.000) | 0.000 (0.000–0.000) | 0.000 |  | within |
| `java.util.HashMap$Node` | 0.000 (0.000–0.000) | 0.000 (0.000–0.000) | 0.000 |  | within |
| `org.acme.Fruit` | 10.000 (10.000–10.000) | 10.000 (10.000–10.000) | 0.000 | 0.0% | within |

## Runs

| Side | Run | Minutes | Requests | Throughput (req/s) | RSS after load (MiB) |
| --- | --- | ---: | ---: | ---: | ---: |
| A | 20261211-1100-baseline-epsilon-1 | 5.2 | 400,000 |  |  |
| A | 20261211-1100-baseline-epsilon-2 | 5.2 | 420,000 |  |  |
| B | 20261211-1100-hib-vc-entitykey-epsilon-1 | 5.2 | 410,000 |  |  |
| B | 20261211-1100-hib-vc-entitykey-epsilon-2 | 5.2 | 405,000 |  |  |
