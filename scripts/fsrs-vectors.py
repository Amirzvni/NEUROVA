# Generates FSRS reference vectors with py-fsrs (fuzz off) for NEUROVA's Swift port.
import json, random, sys
from datetime import datetime, timedelta, timezone
from fsrs import Scheduler, Card, Rating
from fsrs.scheduler import DEFAULT_PARAMETERS

rng = random.Random(20261129)
start = datetime(2026, 1, 5, 9, 0, tzinfo=timezone.utc)
configs = [
    dict(desired_retention=0.9),
    dict(desired_retention=0.85, maximum_interval=365),
    dict(desired_retention=0.95, learning_steps=[timedelta(minutes=1)], relearning_steps=[]),
    dict(desired_retention=0.9, learning_steps=[], relearning_steps=[timedelta(minutes=5), timedelta(minutes=30)]),
]
cases = []
for ci, cfg in enumerate(configs):
    sched = Scheduler(enable_fuzzing=False, **cfg)
    for n in range(60):
        card = Card(card_id=n + 1, due=start)
        now = start
        steps = []
        for i in range(rng.randint(3, 16)):
            r = rng.choices([1, 2, 3, 4], weights=[2, 2, 5, 1])[0]
            # Review roughly when due: sometimes early, sometimes late, sometimes the same day.
            gap = (card.due - now).total_seconds()
            mode = rng.random()
            if mode < 0.15:
                gap = gap * rng.uniform(0.2, 0.9)
            elif mode < 0.35:
                gap = gap * rng.uniform(1.1, 3.0) + rng.randint(0, 3) * 86400
            elif mode < 0.45:
                gap = rng.randint(60, 6 * 3600)
            now = now + timedelta(seconds=max(30, int(gap)))
            card, _ = sched.review_card(card, Rating(r), now)
            steps.append(dict(rating=r, at=now.timestamp(), state=int(card.state), step=card.step,
                              stability=card.stability, difficulty=card.difficulty, due=card.due.timestamp()))
        cases.append(dict(config=ci, steps=steps))

def cfg_json(c):
    return dict(desired_retention=c["desired_retention"], maximum_interval=c.get("maximum_interval", 36500),
                learning_steps=[int(s.total_seconds()) for s in c.get("learning_steps", [timedelta(minutes=1), timedelta(minutes=10)])],
                relearning_steps=[int(s.total_seconds()) for s in c.get("relearning_steps", [timedelta(minutes=10)])])

out = dict(source="py-fsrs 6.3.4 (enable_fuzzing=False)", parameters=list(DEFAULT_PARAMETERS),
           configs=[cfg_json(c) for c in configs], cases=cases)
with open(sys.argv[1], "w") as f:
    json.dump(out, f, indent=0)
print(len(cases), "cases", sum(len(c["steps"]) for c in cases), "reviews")
