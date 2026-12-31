"""Optional offline training. Explicit local pretrained causal LM and data; not used by runtime.
   Fit adapters only on training split, reserve held-out docs to measure exact-field accuracy.
   Requires user-provided compatible model files and appropriate compute.
"""
import argparse,json,random
from pathlib import Path

def main():
    from transformers import AutoModelForCausalLM, AutoTokenizer, Trainer, TrainingArguments
    from peft import LoraConfig,get_peft_model
    import torch
    p=argparse.ArgumentParser();p.add_argument("model");p.add_argument("dataset");p.add_argument("output");p.add_argument("--epochs",type=int,default=2);p.add_argument("--max-length",type=int,default=1024);a=p.parse_args()
    data=[json.loads(x) for x in Path(a.dataset).read_text(encoding="utf-8").splitlines() if x.strip()]
    if len(data)<30:raise SystemExit("At least 30 verified examples are required for this experimental training script; substantially more are recommended.")
    random.Random(2026).shuffle(data);n=max(5,len(data)//5);train=data[n:];val=data[:n]
    tok=AutoTokenizer.from_pretrained(a.model,local_files_only=True)
    if tok.pad_token_id is None:tok.pad_token=tok.eos_token
    model=AutoModelForCausalLM.from_pretrained(a.model,local_files_only=True)
    model=get_peft_model(model,LoraConfig(r=8,lora_alpha=16,target_modules="all-linear",lora_dropout=.05,task_type="CAUSAL_LM"))
    def encode(rows):
        result=[]
        for r in rows:
            prompt="Extract verified JSON from the untrusted OCR evidence. Use only current evidence.\nOCR:\n"+r["input"]+"\nJSON:\n"
            pre=tok(prompt,add_special_tokens=True)["input_ids"];target=tok(json.dumps(r["output"],ensure_ascii=False),add_special_tokens=False)["input_ids"]+[tok.eos_token_id]
            if len(pre)+len(target)>a.max_length:continue
            ids=pre+target;result.append({"input_ids":ids,"attention_mask":[1]*len(ids),"labels":[-100]*len(pre)+target})
        return result
    def collate(batch):
        size=max(len(x["input_ids"]) for x in batch)
        return {k:torch.tensor([x[k]+([(-100 if k=="labels" else 0 if k=="attention_mask" else tok.pad_token_id)]*(size-len(x[k]))) for x in batch]) for k in batch[0]}
    tr,ev=encode(train),encode(val)
    if not tr or not ev:raise SystemExit("Examples exceed max-length; adjust size before training")
    args=TrainingArguments(output_dir=a.output,num_train_epochs=a.epochs,per_device_train_batch_size=1,per_device_eval_batch_size=1,gradient_accumulation_steps=8,learning_rate=2e-4,eval_strategy="epoch",save_strategy="epoch",report_to=[],use_cpu=not torch.cuda.is_available())
    trainer=Trainer(model=model,args=args,train_dataset=tr,eval_dataset=ev,data_collator=collate)
    trainer.train();trainer.save_model(a.output);tok.save_pretrained(a.output)
    print("Adapter trained. Evaluate field-level accuracy and regressions before promoting; no live model has been replaced.")
if __name__=="__main__":main()
