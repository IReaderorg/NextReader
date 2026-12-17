pub(crate) struct Sample {
    pub id: &'static str,
    pub title: &'static str,
    pub author: &'static str,
    pub text: &'static str,
}

pub(crate) const SHELF: &[Sample] = &[
    Sample {
        id: "ferry",
        title: "The Night Ferry",
        author: "Nora Vale",
        text: "The last ferry left the island at eleven. At eleven fifteen, with the pier lights already out, Mara heard a bicycle bell halfway across the water.

She set her mug on the ticket counter. A single lamp was coming towards her, bobbing with the slow, uneven rhythm of somebody pedalling uphill.

By the time she found the key to the gate, the cyclist had dismounted. He was shaking seawater out of the morning paper.

“Your father said you might be up,” he said.",
    },
    Sample {
        id: "orchard",
        title: "Wild Orchard",
        author: "Inez Rowe",
        text: "On the first warm day in March we carried the kitchen table into the orchard. It took three of us to get it past the pear tree, and another half hour to convince our mother that it could stay there.

She came outside with a spool of red thread and tied one end to a low branch.

“This is where the house used to start,” she told us. “Now help me find the other corners.”",
    },
    Sample {
        id: "atlas",
        title: "An Atlas of Rain",
        author: "Ellis Park",
        text: "At the weather station, the maps were stored in a chest of shallow drawers. The bottom drawer stuck in damp weather, which meant I had been there nearly six months before I saw what it contained.

Someone had drawn our town in exquisite detail on a square of cotton. There was the bakery, the footbridge, the line of poplars along the canal.

And there, in small blue stitches, was the path of every drop that had fallen on my roof.",
    },
];
