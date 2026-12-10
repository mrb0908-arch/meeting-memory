#!/usr/bin/env python3
"""Generate the sample meeting used by the tests (about two minutes, three speakers).

Speech comes from CMU Flite (`brew install flite`) and its CMU ARCTIC voices, which may be
used and redistributed freely, including commercially (see Fixtures/README.md).
`afconvert` (built into macOS) encodes the AAC file.
Writes Fixtures/SampleMeeting.m4a and Fixtures/SampleMeeting.json (the script with timings).

    python3 -I Scripts/make-sample-meeting.py [--out DIR]
"""
import json
import os
import subprocess
import sys
import tempfile
import wave

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT_DIR = os.path.join(ROOT, "Fixtures")
RATE = 16000
PAUSE_SECONDS = 0.7
STRETCH = "1.08"  # a little slower than Flite's default

VOICES = {
    "Alex": "rms",
    "Jordan": "awb",
    "Priya": "slt",
}

# How a word is said when Flite's own reading gets misheard. The script keeps the written word.
SAY = {
    "FAQ": "eff ay queue",
}

SCRIPT = [
    ("Alex", "Okay, let's get started. Jordan, Priya, thanks for joining."),
    ("Jordan", "Happy to be here. I have an update on the beta. Most of the feedback from testers was about onboarding."),
    ("Priya", "Same on my side. Testers like the meal planner, but the first run asks too many questions."),
    ("Alex", "Good. So the big question today is the launch date. We had talked about February tenth."),
    ("Jordan", "I don't think February tenth is realistic. App Store review takes at least a week."),
    ("Priya", "Agreed. If we move it to March third, we also get time to fix the onboarding."),
    ("Alex", "Okay. We decided to move the public launch to March third. Let's lock that in."),
    ("Jordan", "Sounds good. I'll update the press kit and the landing page by Friday."),
    ("Alex", "Priya, can you write the onboarding checklist by next Tuesday?"),
    ("Priya", "Yes, I can do that. I'll also record a short demo video for the website."),
    ("Alex", "Great. Next topic is pricing. We're thinking twenty dollars a year for the Premium plan."),
    ("Jordan", "I like that. A monthly price feels like too much for a recipe app."),
    ("Priya", "We should still offer a free trial. Fourteen days feels right."),
    ("Alex", "Let's go with a fourteen day free trial and twenty dollars a year for Premium."),
    ("Jordan", "One risk. The budget for ads is only two thousand dollars, so we need to be careful where we spend it."),
    ("Alex", "We need to review the ad budget before the end of the month. I'll set up a meeting with the marketing team."),
    ("Priya", "Last thing. Who is answering customer questions during launch week?"),
    ("Jordan", "I can cover support during launch week. I'll draft the FAQ tomorrow."),
    ("Alex", "Perfect. To recap: the launch moves to March third, Premium is twenty dollars a year with a fourteen day trial, Jordan updates the press kit by Friday, and Priya writes the onboarding checklist by next Tuesday. Thanks, everyone."),
]


def speak_to_wav(text: str, voice: str, path: str) -> None:
    for word, spoken in SAY.items():
        text = text.replace(word, spoken)
    subprocess.run(["flite", "-voice", voice, "--setf", f"duration_stretch={STRETCH}", "-t", text, "-o", path], check=True)


def main() -> int:
    out_dir = sys.argv[sys.argv.index("--out") + 1] if "--out" in sys.argv else OUT_DIR
    os.makedirs(out_dir, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        frames = bytearray()
        timeline = []
        cursor = 0
        silence = b"\x00\x00" * int(RATE * PAUSE_SECONDS)
        frames += b"\x00\x00" * int(RATE * 0.5)
        cursor += int(RATE * 0.5)
        for index, (speaker, text) in enumerate(SCRIPT):
            path = os.path.join(tmp, f"line{index:02d}.wav")
            speak_to_wav(text, VOICES[speaker], path)
            with wave.open(path, "rb") as clip:
                assert clip.getframerate() == RATE and clip.getnchannels() == 1 and clip.getsampwidth() == 2
                data = clip.readframes(clip.getnframes())
            start = cursor / RATE
            frames += data
            cursor += len(data) // 2
            timeline.append({"speaker": speaker, "voice": VOICES[speaker], "text": text,
                             "start": round(start, 2), "end": round(cursor / RATE, 2)})
            frames += silence
            cursor += len(silence) // 2
        wav_path = os.path.join(tmp, "meeting.wav")
        with wave.open(wav_path, "wb") as out:
            out.setnchannels(1)
            out.setsampwidth(2)
            out.setframerate(RATE)
            out.writeframes(bytes(frames))
        m4a_path = os.path.join(out_dir, "SampleMeeting.m4a")
        if os.path.exists(m4a_path):
            os.remove(m4a_path)
        subprocess.run(["afconvert", "-f", "m4af", "-d", "aac", "-b", "32000", wav_path, m4a_path], check=True)
    duration = cursor / RATE
    with open(os.path.join(out_dir, "SampleMeeting.json"), "w") as f:
        json.dump({"title": "Launch Planning Sync", "duration": round(duration, 2), "lines": timeline}, f, indent=2)
        f.write("\n")
    print(f"Wrote {m4a_path} ({duration:.1f} s, {len(SCRIPT)} lines)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
