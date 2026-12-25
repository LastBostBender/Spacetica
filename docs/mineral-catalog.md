# Mineral catalogue

Spacetica defines 66 raw science minerals across six generations. Each generation contains exactly:

- 6 common minerals
- 4 rare minerals
- 1 epic mineral

Rarity is a prospecting-frequency classification, not a quality, price, or crafting-value classification.

## Relative probe weights

The weighted resource draw uses these relative selection weights:

| Rarity | Selection weight |
|---|---:|
| Common | 50 |
| Rare | 15 |
| Epic | 5 |

These weights affect only the resource-selection draw after a probe cycle has already passed its discovery-probability check. They do not change the ring's probability of producing a find, sampling interval, quantity range, payload capacity, or probe life.

## Catalogue

| Generation | Common (6) | Rare (4) | Epic (1) |
|---|---|---|---|
| I | Mineral de cobre, Chatarix, Ferrumbio, Nicotril, Cobaltrón, Plomurio | Vanadisco, Titanurio, Osmelita, Iridón | Xenocristal |
| II | Ñorbio, Tragoluz, Brumario, Grafenio, Silicónix, Ferraluz | Paladrito, Rodonio, Luminita, Vortelita | Cronocuarzo |
| III | Escarchón, Fulgorcio, Heliodrón, Plasmurio, Carbonio, Cuarzón | Neodimio, Vantrax, Prismalio, Densitio | Taquionita |
| IV | Sombrerio, Pedorio, Zumbalita, Chisporón, Volframio, Cinetita | Obsidrón, Gravital, Arcanita, Umbrelio | Singularita |
| V | Solomio, Mordeluz, Revoltio, Tardalio, Ferrolux, Silvetrio | Quasarita, Nucleón, Isotoprax, Magnetrilo | Estelario |
| VI | Pompurio, Raróxido, Estropicio, Mugrélula, Ñambrio, Hiperón | Vacuolita, Exoterrio, Planckita, Gravitón | Omniferrita |

All minerals remain raw solid science materials measured in kilograms. Their current baseline density, cargo volume, and reference price are intentionally uniform; rarity alone does not imply an economic or fabrication advantage.

## Ring and research eligibility

Each mineral is eligible in its generation's ring and the next two rings, capped at ring VI. Existing ring-specific quantity ranges are preserved. A mineral becomes eligible only when an onboard science specialist has unlocked a research node whose `resource_discovery` reward includes that mineral. The probe sampling function checks unlocked research progress directly, so previously unlocked nodes remain valid when their reward catalogue is expanded.
