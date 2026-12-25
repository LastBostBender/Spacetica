# Catálogo de combustibles

Este documento describe el catálogo inicial operativo. Los desbloqueos indicados son metadatos de diseño: esta fase no los conecta al sistema de investigación.

## Reglas

- Petrolongo conserva la identidad del bien existente `petreoro`.
- Petrolongo refinado consume un 2 % menos que Petrolongo; el factor está registrado como metadato y todavía no modifica el consumo de motores.
- Los precios de referencia se almacenan en créditos enteros. Se redondea al crédito más cercano la progresión `40 × 1.8^(generación - 1)`.
- Solo los perfiles eficientes son sólidos, se miden en kg y usan densidad para calcular el volumen de bodega.
- Económicos y potenciadores son líquidos, se miden en litros y ocupan 0,001 m³ por litro, sin densidad.
- Los combustibles nuevos no son comprables a NPC en esta fase. Los bienes del canal mercado pueden venderse a NPC en planetas especializados, con la excepción vocacional global de combustible.
- No se definen recetas, materias primas, compatibilidad motor-combustible ni cambios de velocidad o consumo real en esta fase.

## Catálogo

| Generación / nodo | Combustible | Perfil | Estado / unidad | Precio base | Densidad kg/m³ |
|---|---|---|---|---:|---:|
| G1-N1 | Petrolongo | Base | Líquido / L | 40 | — |
| G1-N3 | Petrolongo refinado | Refinado | Líquido / L | 44 | — |
| G2-N1 | Plasmatrón | Económico | Líquido / L | 72 | — |
| G2-N1 | Hidroñón | Eficiente | Sólido / kg | 72 | 900 |
| G2-N1 | Ñametano | Potenciador | Líquido / L | 72 | — |
| G3-N1 | Azufrónico | Económico | Líquido / L | 130 | — |
| G3-N1 | Cuanturrio | Eficiente | Sólido / kg | 130 | 600 |
| G3-N1 | Negruterio | Potenciador | Líquido / L | 130 | — |
| G4-N1 | Antracósmica | Económico | Líquido / L | 233 | — |
| G4-N1 | Ionococo | Eficiente | Sólido / kg | 233 | 400 |
| G4-N1 | Neutripio | Potenciador | Líquido / L | 233 | — |
| G5-N1 | Baritongo | Económico | Líquido / L | 420 | — |
| G5-N1 | Crionio | Eficiente | Sólido / kg | 420 | 600 |
| G5-N1 | Fotonguete | Potenciador | Líquido / L | 420 | — |
| G6-N1 | Quarkóleo | Económico | Líquido / L | 756 | — |
| G6-N1 | Neutrónix | Eficiente | Sólido / kg | 756 | 900 |
| G6-N1 | Voltrano | Potenciador | Líquido / L | 756 | — |
| G6-N14 | Magnetongo | Económico | Líquido / L | 756 | — |
| G6-N14 | Criovórtice | Eficiente | Sólido / kg | 756 | 900 |
| G6-N14 | Ñamplasma | Potenciador | Líquido / L | 756 | — |

## Fabricación de productos líquidos

La fabricación conserva el consumo de ingredientes desde bodega y depósitos. Para productos finales líquidos:

1. Al iniciar el trabajo se reserva capacidad en depósitos compatibles.
2. La reserva se distribuye entre depósitos vacíos o que ya contienen el mismo líquido.
3. Las compras, el almacenamiento manual y el desmontaje de depósitos respetan las reservas.
4. Cada unidad fabricada se entrega directamente al depósito reservado; no ocupa bodega.
5. Los productos sólidos siguen reservando bodega y se entregan a inventario según su volumen por kg.

Las reservas son internas, con RLS y privilegios directos revocados. No se han creado recetas ni ejecutado trabajos de fabricación en esta fase.
