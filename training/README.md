# Student extractor training
The included **smart-pattern-1** model learns automatically from approved examples.
Its encoder hashes observed character trigrams, builds an owner-scoped cosine retrieval index,
and its decoder applies evidence-backed label mappings with a minimum of two consistent examples.
It learns image enhancement preferences and provider feedback counts, not past monetary values.
No manual AI server is necessary for it.

The experimental LoRA script is separate: export approved examples using the authenticated
learning/export endpoint or export_local.py; select a compatible already-downloaded open-weight
causal language model with suitable license and sufficient hardware. Install requirements in a
separate environment, then run:
```
python finetune_lora.py /path/to/local/model approved-training.jsonl ./student-adapter
```
Do not train on sensitive documents without permission. Keep a held-out set by vendor/layout
and benchmark exact match for fields, hallucination rate, amount checks, and multilingual OCR.
Training an independent large foundation model or automatically hosting a student LLM is not
part of the free Render deployment. The optional neural training code has not been executed.
