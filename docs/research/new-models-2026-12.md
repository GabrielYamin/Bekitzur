# Models released since the October research

Checked on December 29, 2026, for what came out after [notes-models-2026-10.md](notes-models-2026-10.md) and [speech-models-2026-10.md](speech-models-2026-10.md). Sources are the publishers' model cards and file lists, and the leaderboards' own data. Figures marked *estimate* are arithmetic from published sizes. TheWhisper and Qwen4 were then run on an M4 Pro with 48 GB; those results are in [Measured](#measured).

## Verdict

- **Hebrew speech: keep ivrit.ai's whisper-large-v3-turbo.** It's the second-best open model on ivrit.ai's leaderboard, a hair behind ivrit.ai's own larger one.
- **English speech: switch to TheWhisper large-v3-turbo.** It made half the word errors on meetings, at the same speed, and tells Hebrew from English at least as well, so it takes the current model's place in both jobs. It writes many more filler words.
- **Notes: keep Gemma 4 26B-A4B.** Qwen4-35B-A3B finds more in real Conversations, but also gets more wrong, takes twice as long, and needs about 23 GB.

## Measured

December 29, 2026.

### TheWhisper against the current English model

whisper.cpp 1.9.5, greedy defaults, the same clips for both. Word error rate, %, after evening out case, punctuation, contractions, numbers, and filler words with a simple normalizer, so not comparable with the leaderboard's figures. The range is a 95% bootstrap over clips.

| Set | Clips | Current | TheWhisper | Range of the difference |
|---|---|---|---|---|
| AMI meetings, cleaned | 296 | 14.4 | 7.2 | -8.4 to -5.8 |
| Earnings-22 calls | 199 | 11.0 | 8.2 | -4.0 to -1.7 |
| FLEURS English | 60 | 6.6 | 5.6 | -1.7 to -0.3 |
| FLEURS Russian | 60 | 6.5 | 5.3 | -2.4 to 0.0 |
| FLEURS Arabic | 60 | 13.0 | 7.6 | -8.2 to -3.0 |
| FLEURS French | 60 | 7.9 | 7.2 | -2.0 to +0.5 |
| FLEURS Spanish | 60 | 4.1 | 4.3 | -0.3 to +0.6 |
| FLEURS German | 60 | 5.5 | 5.3 | -1.3 to +0.9 |
| FLEURS Ukrainian | 60 | 7.9 | 6.5 | -3.0 to +0.1 |
| FLEURS Hebrew | 60 | 29.3 | 28.6 | -3.4 to +1.5 |

- **Telling languages apart.** On the Hebrew clips TheWhisper heard Hebrew in 58 of 60, and the current model in 57. On the other seven languages both were right every time.
- **Hebrew or English in 34 real Conversations**, from their first seconds of speech: after 3 seconds TheWhisper was right in 20 and the current model in 15, after 5 in 28 and 25, after 10 in 33 and 32, and after 30 in 33 and 33. After 10 seconds, where Bekitzur first decides, it was right and at least 95% sure in 33 against 27. Both miss the same one.
- **Two real English calls**, 38 and 52 minutes, through Bekitzur's live transcription: the same speed, and start times of the words both wrote within 0.02 s at the median and 0.08 s at the 95th percentile.
- **Habits.** It writes "um" and "uh" far more, 202 times against 26 in the two calls, and makes up "Thank you" in quiet moments less.
- **The file.** TheStage AI changed its weights on December 1, and only [cstr's conversion](https://huggingface.co/cstr/thewhisper-large-v3-turbo-GGML) to whisper.cpp's format has the new ones: compared tensor by tensor with TheStage AI's file, all 587 match, 235 of them after rounding to 16 bits. [An October conversion](https://huggingface.co/unileon-robotics/thewhisper-large-v3-turbo-GGML) has the weights from before, which got Hebrew wholly wrong (116% word errors), never recognized it, and made up "I think that's why I'm not sure" in quiet moments.

### Qwen4-35B-A3B against Gemma 4 26B-A4B

4-bit files on llama.cpp b13795, thinking off, always the likeliest word, through Bekitzur's own Notes process.

| | Gemma 4 | Qwen4 |
|---|---|---|
| Five test Conversations: Action Items found | 30/30 | 30/30 |
| Owners wrong | 3 | 2 |
| Due dates wrong | 1 | 0 |
| Decisions or questions that aren't in the key | 0 | 3 |
| Time, five test Conversations | 154 s | 236 s |
| Time, seven real Conversations | 265 s | 542 s |
| Memory | 16.5 GB | 22.6 to 23.3 GB |

On the seven real Conversations (six in Hebrew) Qwen4 wrote 31 Action Items against 15. Read against the Transcripts of the Hebrew ones, in full for three and in part for two:

- It caught real commitments that Gemma left out, and its owners were more often right.
- It also stated things nobody said: a file link in place of a misheard word, a product name made from an ordinary Hebrew word, and a decision that was in fact put off.
- In two of the seven it listed up to hundreds of turns as the source of one Open Question. A limit in the grammar would stop that.
- Gemma made fewer claims, but it got some owners wrong too, and once wrote a due phrase in Arabic.

## Hebrew speech

ivrit.ai's leaderboard moved to [its own site](https://leaderboard.ivrit.ai/), with more test sets, updated December 24, 2026. Word error rate, %, from its [data file](https://leaderboard.ivrit.ai/leaderboard.csv):

| Open model | eval-d1 | WhatsApp | SASpeech | FLEURS, cleaned | Mean of all sets |
|---|---|---|---|---|---|
| ivrit.ai whisper-large-v3 | 5.0 | 7.2 | 6.2 | 10.3 | 15.1 |
| ivrit.ai whisper-large-v3-turbo (current) | 5.1 | 7.3 | 6.4 | 11.1 | 15.2 |
| HebSTT he v11, a fine-tune of the current one for phone calls | 5.5 | 7.9 | 6.4 | 11.8 | 15.0 |
| Parakeet TDT 0.6B v3, Hebrew fine-tune | 5.6 | 8.4 | 7.2 | 16.1 | 16.8 |
| OpenAI whisper-large-v3-turbo | 8.5 | 12.5 | 10.3 | 20.9 | 23.0 |

- The leaderboard ranks by Elo over all its sets, not by the mean.
- [KolAI-STT](https://huggingface.co/kolai-he/KolAI-STT), another phone-call fine-tune of the current model, reports 7.01% against 7.22% on eval-d1 at 8 kHz. That's its author's own test, of telephone audio.

## English speech

Word error rate, %, on the Open ASR Leaderboard v1.18.0 (December 4, 2026), as listed in [Cohere's card](https://huggingface.co/CohereLabs/cohere-transcribe-2.0):

| Model | Average of 9 sets | AMI meetings | Conversational |
|---|---|---|---|
| Cohere Transcribe 2.0, 2B | 4.97 | 6.52 | 11.61 |
| TheWhisper large-v3-turbo | 5.65 | 7.01 | 12.31 |
| Cohere Transcribe 2.0 Nano, 450M | 5.77 | 7.70 | 12.26 |
| Parakeet Ultra | 6.56 | 8.42 | 13.03 |
| Whisper large-v3 | 8.24 | 13.63 | 15.66 |

The current model, OpenAI's whisper-large-v3-turbo, isn't in that table. October's version of the leaderboard, with other test sets, had it at 7.64 on average and 13.88 on AMI.

- **[TheWhisper large-v3-turbo](https://huggingface.co/TheStageAI/thewhisper-large-v3-turbo)** is a fine-tune of the current English model, CC-BY-4.0. Third parties have converted it to whisper.cpp's format ([one](https://huggingface.co/cstr/thewhisper-large-v3-turbo-GGML)), so it's a file swap. Its card lists 39 languages, not Hebrew, but it still knows Hebrew as well as the current model does ([Measured](#measured)).
- **[Cohere Transcribe 2.0](https://huggingface.co/CohereLabs/cohere-transcribe-2.0)** is Apache 2.0, with word times and 14 languages, not Hebrew. FluidAudio's [Core ML build](https://huggingface.co/FluidInference/cohere-transcribe-2.0-coreml) is about 4 GB. It would need a newer FluidAudio than Bekitzur's 0.17.7 and a second transcription engine. llama.cpp's build of it has [no word times](https://huggingface.co/ggml-org/cohere-transcribe-2.0-GGUF).

## Notes

No new Gemma chat model, DictaLM, or gpt-oss since October. [Dicta's leaderboard](https://huggingface.co/datasets/hebrew-llm-leaderboard/chat-results) and [AlephBench](https://huggingface.co/datasets/HebArabNlpProject/AlephBench) were last updated in August, so none of the models below is on them.

| Model, release | Active / total | 4-bit file | Memory | Thinking off | Hebrew |
|---|---|---|---|---|---|
| Gemma 4 26B-A4B (current) | 3.8B / 25B | 14.4 GB | 16 to 18 GB | Yes | Tested |
| [Qwen4-35B-A3B](https://huggingface.co/Qwen/Qwen4-35B-A3B), December 3 | 3B / 35B, plus 20B of n-gram embeddings | [32.9 GB](https://huggingface.co/ggml-org/Qwen4-35B-A3B-GGUF) | About 22 GB, *estimate*: the n-gram table is read from disk | Yes | No result |
| [Inkling 2 Mini](https://huggingface.co/thinkingmachines/Inkling-2-Mini), November 20 | 5B / 26B, layers looped | [17.6 GB](https://huggingface.co/ggml-org/Inkling-2-Mini-GGUF) | Made for 32 GB Macs | Yes | No result; the card says output can be worse outside English |
| [Muse Glimmer 1.5 30B](https://huggingface.co/meta-models/Muse-Glimmer-1.5-30B), December 10 | Dense, 30B | [15.7 GB](https://huggingface.co/meta-models/Muse-Glimmer-1.5-30B-GGUF) | About 18 GB, *estimate* | No, low at least | No result |

- **Qwen4** recommends sampling with a presence penalty when thinking is off, where Bekitzur always takes the likeliest word. Both ways need testing.
- **Muse Glimmer 1.5** scores far above 1.0 in Meta's table, mostly on coding and agent tasks. It's dense, so slower than the current model, and it always thinks.
- **Mistral 5 Nano (NemoChonk 95B)** [lists Hebrew](https://huggingface.co/mistralai/NemoChonk-Nano-95B-A7B-Preview), but the smallest file from llama.cpp's organization is [44 GB](https://huggingface.co/ggml-org/NemoChonk-Nano-95B-A7B-Preview-GGUF), too big for a 48 GB Mac.
- **[LemonGlimmer Hebrew 30B](https://huggingface.co/Lemonbuds/LemonGlimmer-Hebrew-30B-GGUF)** is Muse Glimmer 1.5 compressed to under 3 bits with some Hebrew in the calibration, not trained on Hebrew. Its authors say they can't show that it's better in Hebrew.
- Bekitzur's llama.cpp is from October 15, before all three came out, so using one means updating it.

## Not tested

- Inkling 2 Mini, the one new Notes model made for 32 GB Macs.
- Cohere Transcribe 2.0, a little more accurate than TheWhisper on paper, but with fewer languages and a second engine to add.
- Qwen4 with its recommended sampling, in place of always taking the likeliest word.
