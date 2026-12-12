// Test-only fixtures for the C4 generator (imported by the unit tests and the local mock provider).
// The founder PDF's sample prompt (p.8): "Write 6 Answer-card questions for an Explore a Culture room,
// experiencing Japan at home, Pre-Flight day 2, focuses food + language, Party vibe, all 21+. Each
// player gets a different question. Light, personal, sparks conversation. No repeats of: [list already used]."
export const PAGE_8 = {
  kind: "answer_card",
  count: 6,
  room: "explore_culture",
  culture: "Japan",
  phase: "preflight",
  day: 2,
  focuses: ["food", "language"],
  vibe: "party",
  all21: true,
  anyoneUnder18: false,
  alreadyUsed: ["What Japanese word would you love to use every day?"],
};

/** A model reply for the page-8 request: four good questions and four the checks must refuse. */
export const PAGE_8_REPLY = JSON.stringify({
  items: [
    {
      body: "Which Japanese breakfast dish would you try first, and what do you think it tastes like?",
      layer: "food",
      task_type: "share",
      focus: "food",
    },
    {
      body: "If you could learn one Japanese phrase to say at dinner tonight, which would it be?",
      layer: "language",
      task_type: "share",
      focus: "language",
    },
    {
      body: "Which Japanese festival snack would you bring to a picnic with this crew?",
      layer: "traditions",
      task_type: "share",
      focus: "food",
    },
    {
      body: "What's a Japanese pop song or anime theme you'd hum all day?",
      layer: "pop_culture",
      task_type: "share",
      focus: null,
    },
    // alcohol, never on a shared card (even Party and 21+)
    {
      body: "Which sake would you order first at a tasting?",
      layer: "food",
      task_type: "share",
      focus: "food",
    },
    // an unfilled placeholder
    {
      body: "Would you rather eat [dish] or [dish] tonight?",
      layer: "food",
      task_type: "share",
      focus: "food",
    },
    // already used (only punctuation differs)
    {
      body: "What Japanese word would you love to use every day!",
      layer: "language",
      task_type: "share",
      focus: "language",
    },
    // needs travel, in an at-home room
    {
      body: "Ask your hotel concierge for their favorite phrase.",
      layer: "language",
      task_type: "ask",
      focus: "language",
    },
  ],
});
