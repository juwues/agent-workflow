const kit = defineVars(
  "kit",
  {
    paper: "#FAF7F1",
    "paper-deep": "#F0ECE4",
    ink: "#1D1713",
    "ink-soft": "#524C47",
    rule: "#D5D0C8",
    "mark-design": "#8DF2CD",
    "on-mark": "#1D1713",
    "band-produkt": "#FCE260"
  },
  { mode: "Light" }
)
const dark = defineMode(kit, "Dark", {
  paper: "#181611",
  "paper-deep": "#23201A",
  ink: "#EEEBE4",
  "ink-soft": "#CBC7BF",
  rule: "#46423B",
  "mark-design": "#6ACAA7",
  "on-mark": "#1A1511",
  "band-produkt": "#72630F"
})

const you1 = ref()
const you2 = ref()

return <Frame name="overview" x={1200} w={1467} h={584} bg={kit.paper} mode={designMode("kit", "Light")}>
  <Frame name="Title" x={40} y={32} flex="col" w={600} gap={8}>
    <Frame name="Heading" flex="col">
      <Frame name="Word" flex="row" py={0} px={6}>
        <Text name="Title" color={kit.ink} size={28} font="Newsreader" italic lineHeight="120.00000476837158%" letterSpacing="-1.5%" fontFeatures={{ liga: true, calt: true }}>From requirement to merged PR</Text>
      </Frame>
    </Frame>
    <Frame name="Under" flex="col" w="fill" gap={6} pl={6}>
      <Frame name="Ink bar" w={67} h={5} bg={kit.ink} />
      <Text name="Caption" w="fill" color={kit["ink-soft"]} size={16} font="Newsreader" italic lineHeight="139.9999976158142%" fontFeatures={{ liga: true, calt: true }}>{"Shape rough ideas or build on concrete user stories and get them done by agents with you in the loop. "}</Text>
    </Frame>
  </Frame>
  <Frame name="Profile" x={942} y={32} flex="col" w={140} gap={2} py={12} px={16} bg={kit.paper} stroke={kit.ink} strokeWidth={1.5} rounded={6}>
    <Text name="Label" w="fill" color={kit.ink} size={20} font="Newsreader" weight="medium" lineHeight="120.00000476837158%" fontFeatures={{ liga: true, calt: true }}>Preferences</Text>
    <Text name="Meta" w="fill" color={kit["ink-soft"]} size={15} font="Source Sans 3" weight={600} lineHeight="129.99999523162842%" fontFeatures={{ liga: true, calt: true }}>/aw-setup</Text>
  </Frame>
  <Frame name="Group coordinate" x={40} y={176} w={1387} h={220} stroke={kit.rule} strokeWidth={1.5} rounded={10}>
    <Text name="Meta" x={16} y={12} color={kit["ink-soft"]} size={15} font="Source Sans 3" weight={600} lineHeight="129.99999523162842%" fontFeatures={{ liga: true, calt: true }}>/aw-coordinate: runs many issues with workers</Text>
  </Frame>
  <Frame name="Issue" x={64} y={232} flex="col" h={94} w={130} gap={2} py={12} px={16} bg={kit.paper} stroke={kit.ink} strokeWidth={1.5} rounded={6}>
    <Text name="Label" w="fill" color={kit.ink} size={20} font="Newsreader" weight="medium" lineHeight="120.00000476837158%" fontFeatures={{ liga: true, calt: true }}>Refine and clarify</Text>
    <Text name="Meta" w="fill" color={kit["ink-soft"]} size={15} font="Source Sans 3" weight={600} lineHeight="129.99999523162842%" fontFeatures={{ liga: true, calt: true }}>/aw-inbox</Text>
  </Frame>
  <Frame name="UI Design" x={242} y={232} flex="col" h={94} w={202} gap={2} py={12} px={16} bg={kit.paper} stroke={kit.ink} strokeWidth={1.5} rounded={6}>
    <Text name="Label" w="fill" color={kit.ink} size={20} font="Newsreader" weight="medium" lineHeight="120.00000476837158%" fontFeatures={{ liga: true, calt: true }}>UI Design Loops</Text>
    <Text name="Meta" w="fill" color={kit["ink-soft"]} size={15} font="Source Sans 3" weight={600} lineHeight="129.99999523162842%" fontFeatures={{ liga: true, calt: true }}>/aw-ui-design</Text>
  </Frame>
  <Frame name="Specify" x={492} y={232} flex="col" h={94} w={150} gap={2} py={12} px={16} bg={kit.paper} stroke={kit.ink} strokeWidth={1.5} rounded={6}>
    <Text name="Label" w="fill" color={kit.ink} size={20} font="Newsreader" weight="medium" lineHeight="120.00000476837158%" fontFeatures={{ liga: true, calt: true }}>{"Tech\nSpecification"}</Text>
    <Text name="Meta" w="fill" color={kit["ink-soft"]} size={15} font="Source Sans 3" weight={600} lineHeight="129.99999523162842%" fontFeatures={{ liga: true, calt: true }}>/aw-specify</Text>
  </Frame>
  <Frame name="Build" x={690} y={232} flex="col" h={94} w={202} gap={2} py={12} px={16} bg={kit.paper} stroke={kit.ink} strokeWidth={1.5} rounded={6}>
    <Frame name="Band" position="absolute" x={10} y={48} flex="row" w={158} h={10}>
      <Vector name="Cap L" w={8} h={14} bg={kit["band-produkt"]} paths={[
        {
          windingRule: "NONZERO",
          data: "M8 0L8 14L4 14C1.3333332538604736 14 0.20000001788139343 12.333333253860474 0.6000000238418579 9L1.399999976158142 4C1.6666666567325592 1.3333332538604736 3.0333333015441895 0 5.5 0L8 0Z"
        }
      ]} />
      <Frame name="Bar" w={142} h={14} grow={1} bg={kit["band-produkt"]} />
      <Vector name="Cap R" w={8} h={14} bg={kit["band-produkt"]} paths={[
        {
          windingRule: "NONZERO",
          data: "M0 0L4 0C6.666666746139526 0 7.8666665852069855 1.3333332538604736 7.599999904632568 4L7 9C6.733333319425583 12.333333253860474 5.233333349227905 14 2.5 14L0 14L0 0Z"
        }
      ]} />
    </Frame>
    <Text name="Label" w="fill" color={kit.ink} size={20} font="Newsreader" weight="medium" lineHeight="120.00000476837158%" fontFeatures={{ liga: true, calt: true }}>{"Build\nproduction-grade"}</Text>
    <Text name="Meta" w="fill" color={kit["ink-soft"]} size={15} font="Source Sans 3" weight={600} lineHeight="129.99999523162842%" fontFeatures={{ liga: true, calt: true }}>/aw-build, never merges</Text>
  </Frame>
  <Frame name="Review and Merge" x={980} y={232} flex="col" h={94} w={173} gap={2} py={12} px={16} bg={kit.paper} stroke={kit.ink} strokeWidth={1.5} rounded={6}>
    <Text name="Label" w="fill" color={kit.ink} size={20} font="Newsreader" weight="medium" lineHeight="120.00000476837158%" fontFeatures={{ liga: true, calt: true }}>Review and merge</Text>
    <Text name="Meta" w="fill" color={kit["ink-soft"]} size={15} font="Source Sans 3" weight={600} lineHeight="129.99999523162842%" fontFeatures={{ liga: true, calt: true }}>/code-review</Text>
  </Frame>
  <Frame name="You" x={694} y={502.2708435058594} flex="row" gap={8} items="center" pt={8} pr={16} pb={8} pl={12} bg={kit["mark-design"]} stroke={kit.ink} strokeWidth={1.5} rounded={999} ref={you1}>
    <Ellipse name="Dot" w={10} h={10} bg={kit["on-mark"]} />
    <Text name="Label" color={kit["on-mark"]} size={20} font="Newsreader" weight="medium" lineHeight="120.00000476837158%" fontFeatures={{ liga: true, calt: true }}>You</Text>
  </Frame>
  <Connector name="Issue to UI Design" from="Issue" to="UI Design" line="straight" stroke="#1D1713" strokeWidth={1.5} />
  <Connector name="UI Design to Specify" from="UI Design" to="Specify" line="straight" stroke="#1D1713" strokeWidth={1.5} />
  <Connector name="Specify to Build" from="Specify" to="Build" line="straight" stroke="#1D1713" strokeWidth={1.5} />
  <Connector name="Build to Review" from="Build" to="Review and Merge" line="straight" stroke="#1D1713" strokeWidth={1.5}>PR</Connector>
  <Connector name="Bypass Issue to Build" from="Issue" to="Build" fromSide="bottom" toSide="bottom" stroke="#524C47" strokeWidth={1.5} dashPattern={[6, 4]}>Fast lane for small, clear issues</Connector>
  <Connector name="Profile to Group" from="Profile" to="Group coordinate" fromSide="bottom" toSide="top" stroke="#1D1713" strokeWidth={1.5}>read by every stage</Connector>
  <Connector name="You to Review" from={you1} to="Group coordinate" fromSide="top" toSide="bottom" line="curved" stroke="#1D1713" strokeWidth={1.5}>Decide</Connector>
  <Frame name="You" x={303.5} y={503.0948791503906} flex="row" gap={8} items="center" pt={8} pr={16} pb={8} pl={12} bg={kit["mark-design"]} stroke={kit.ink} strokeWidth={1.5} rounded={999} ref={you2}>
    <Ellipse name="Dot" w={10} h={10} bg={kit["on-mark"]} />
    <Text name="Label" color={kit["on-mark"]} size={20} font="Newsreader" weight="medium" lineHeight="120.00000476837158%" fontFeatures={{ liga: true, calt: true }}>You</Text>
  </Frame>
  <Connector name="You to Review" from={you2} to="UI Design" line="straight" stroke="#1D1713" strokeWidth={1.5}>See variants in a live prototype and decide or iterate</Connector>
  <Frame name="Decision request" x={805} y={425} flex="row" w={328} bg={kit["paper-deep"]}>
    <Frame name="Content" flex="col" w={327} py={8} px={12}>
      <Text name="Body" w="fill" color={kit.ink} size={15} font="Source Sans 3" lineHeight="145.00000476837158%" fontFeatures={{ liga: true, calt: true }}>High-confidence, easily reversible decisions get made by an agent. Others will be given to you.</Text>
    </Frame>
  </Frame>
  <Frame name="Decision request" x={1125} y={35} flex="row" w={300} bg={kit["paper-deep"]}>
    <Frame name="Content" flex="col" h="fill" w={300} grow={1} py={8} px={12}>
      <Text name="Body" w="fill" color={kit.ink} size={15} font="Source Sans 3" lineHeight="145.00000476837158%" fontFeatures={{ liga: true, calt: true }}>Project facts the stages need: commands, checks, design rules. /aw-setup drafts them from your repo.</Text>
    </Frame>
  </Frame>
  <Frame name="Retrospective" x={1201} y={232} flex="col" h={94} w={202} gap={2} py={12} px={16} bg={kit.paper} stroke={kit.ink} strokeWidth={1.5} rounded={6}>
    <Text name="Label" w="fill" color={kit.ink} size={20} font="Newsreader" weight="medium" lineHeight="120.00000476837158%" fontFeatures={{ liga: true, calt: true }}>Retrospective</Text>
    <Text name="Meta" w="fill" color={kit["ink-soft"]} size={15} font="Source Sans 3" weight={600} lineHeight="129.99999523162842%" fontFeatures={{ liga: true, calt: true }}>/aw-retro, improves skills</Text>
  </Frame>
  <Connector name="Review to Retrospective" from="Review and Merge" to="Retrospective" line="straight" stroke="#1D1713" strokeWidth={1.5} />
</Frame>