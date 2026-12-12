# Third-party notices

onebar's Swift code and scripts are available under the [MIT License](LICENSE).
The following components retain their own terms. In the app, their licenses are
under `Contents/Resources` alongside the data.

- [potion-base-8M](https://huggingface.co/minishlab/potion-base-8M/tree/bf8b056651a2c21b8d2565580b8569da283cab23) from MinishLab provides the local word embeddings. [MIT](Resources/Models/potion/LICENSE), copyright 2024 Thomas van Dongen.
- [TUA-1](https://huggingface.co/MaximusAILabs/TUA-1/tree/a179c4ca9a16cb3f5f1aa2e6dcf4209d73a4f494) from Maximus AI Labs scores candidate controls. [Apache License 2.0](Resources/Models/tua/LICENSE). The frozen lexicon includes material derived from [Needle 2](https://huggingface.co/Cactus-Compute/needle2) by Cactus Compute. See the [upstream notice](Resources/Models/tua/NOTICE).
- [Unicode Emoji 17.0](https://www.unicode.org/Public/17.0.0/emoji/emoji-test.txt) provides emoji sequences and names. See the [Unicode License](Resources/Unicode/LICENSE.txt).
- [Emojibase data 17.0.0](https://www.npmjs.com/package/emojibase-data/v/17.0.0) provides English search keywords and shortcodes. [MIT](Resources/Unicode/EMOJIBASE-LICENSE.txt), copyright 2017–2019 Miles Johnson. The [index builder](scripts/update-emoji-data.sh) combines those names with Unicode's fully qualified emoji.

The release includes the model files. A source build fetches pinned revisions and verifies [SHA-256 hashes](Resources/MODELS.sha256). The models run locally through Swift and Accelerate. App names and icons in onebar come from the apps installed on your Mac.
