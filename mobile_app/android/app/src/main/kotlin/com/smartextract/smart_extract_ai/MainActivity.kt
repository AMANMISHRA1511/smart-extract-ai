package com.smartextract.smart_extract_ai

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import androidx.core.content.FileProvider
import java.net.HttpURLConnection
import java.net.URL
import java.io.File
import java.io.FileOutputStream
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.ColorMatrix
import android.graphics.ColorMatrixColorFilter
import android.graphics.Paint
import android.graphics.pdf.PdfDocument
import android.provider.OpenableColumns
import android.util.Base64
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import com.google.mlkit.vision.text.devanagari.DevanagariTextRecognizerOptions
import com.google.mlkit.nl.translate.Translation
import com.google.mlkit.nl.translate.TranslatorOptions
import com.google.mlkit.nl.translate.TranslateLanguage
import org.json.JSONObject
import java.io.ByteArrayOutputStream

class MainActivity : FlutterFragmentActivity() {
    private var pending: MethodChannel.Result? = null
    private var pendingExport: ByteArray? = null
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "smart_extract/native").setMethodCallHandler { call, result ->
            try {
                when(call.method) {
                    "pick" -> {
                        if(pending!=null){result.error("BUSY","Another file operation is active",null);return@setMethodCallHandler}
                        pending=result
                        startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).setType("image/*").addCategory(Intent.CATEGORY_OPENABLE), 100)
                    }
                    "backupInput" -> {
                        if(pending!=null){result.error("BUSY","Another file operation is active",null);return@setMethodCallHandler}
                        pending=result
                        val intent=Intent(Intent.ACTION_OPEN_DOCUMENT).setType("*/*").addCategory(Intent.CATEGORY_OPENABLE)
                        intent.putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("application/json","text/plain"))
                        startActivityForResult(intent, 102)
                    }
                    "installUpdate" -> installUpdate(call.argument<String>("url") ?: "", result)
                    "ocr" -> recognize(call.argument<String>("data")!!,call.argument<String>("language") ?: "eng",call.argument<String>("preferred") ?: "",result)
                    "translate" -> translate(call.argument<String>("text") ?: "",call.argument<String>("language") ?: "en",result)
                    "download" -> export(call.argument<String>("name") ?: "document.json",call.argument<String>("type") ?: "application/json", (call.argument<String>("data") ?: "").toByteArray(Charsets.UTF_8),result)
                    "pdf" -> export(call.argument<String>("name") ?: "document.pdf","application/pdf",pdf(call.argument<Map<String,Any?>>("data") ?: emptyMap()),result)
                    else -> result.notImplemented()
                }
            } catch(e:Exception){result.error("NATIVE_ERROR",e.message,null)}
        }
    }
    private fun installUpdate(url:String,result:MethodChannel.Result) {
        val uri=try{Uri.parse(url)}catch(_:Exception){null}
        if(uri==null || uri.scheme!="https" || uri.host!="github.com"){
            result.error("UPDATE_URL","Only a SmartExtract GitHub release can be installed.",null);return
        }
        if(Build.VERSION.SDK_INT>=26 && !packageManager.canRequestPackageInstalls()){
            startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,Uri.parse("package:$packageName")))
            result.error("INSTALL_PERMISSION","Allow SmartExtract to install updates in Android settings, then tap Update now again.",null);return
        }
        Thread {
            try {
                val connection=(URL(url).openConnection() as HttpURLConnection).apply {
                    connectTimeout=15000
                    readTimeout=60000
                    instanceFollowRedirects=true
                }
                connection.connect()
                if(connection.responseCode !in 200..299) throw IllegalStateException("GitHub update download failed (${connection.responseCode}).")
                val dir=File(cacheDir,"updates").apply{mkdirs()}
                val apk=File(dir,"smartextract-update.apk")
                connection.inputStream.use { input ->
                    FileOutputStream(apk).use { output ->
                        val buffer=ByteArray(65536)
                        var total=0L
                        while(true){
                            val n=input.read(buffer)
                            if(n<0)break
                            total+=n
                            if(total>300L*1024*1024)throw IllegalArgumentException("Update APK is too large.")
                            output.write(buffer,0,n)
                        }
                        output.fd.sync()
                    }
                }
                connection.disconnect()
                val archive=packageManager.getPackageArchiveInfo(apk.absolutePath,PackageManager.GET_SIGNING_CERTIFICATES)
                    ?: throw IllegalStateException("Downloaded file is not a valid Android APK.")
                if(archive.packageName!=packageName)throw IllegalStateException("This update is for a different app.")
                val installed=packageManager.getPackageInfo(packageName,PackageManager.GET_SIGNING_CERTIFICATES)
                fun fingerprints(info:PackageInfo):Set<String> =
                    if(Build.VERSION.SDK_INT>=28) info.signingInfo?.apkContentsSigners?.map{Base64.encodeToString(it.toByteArray(),Base64.NO_WRAP)}?.toSet() ?: emptySet()
                    else info.signatures?.map{Base64.encodeToString(it.toByteArray(),Base64.NO_WRAP)}?.toSet() ?: emptySet()
                if(fingerprints(archive).isEmpty() || fingerprints(archive)!=fingerprints(installed))
                    throw IllegalStateException("Update signing key does not match this installation. Update was stopped to protect your data.")
                runOnUiThread {
                    try {
                        val fileUri=FileProvider.getUriForFile(this,"${packageName}.fileprovider",apk)
                        val install=Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(fileUri,"application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        startActivity(install)
                        result.success("installer_opened")
                    } catch(e:Exception) {
                        result.error("UPDATE_INSTALL",e.message,null)
                    }
                }
            } catch(e:Exception) {
                runOnUiThread { result.error("UPDATE_FAILED",e.message,null) }
            }
        }.start()
    }

    private fun export(name:String,type:String,bytes:ByteArray,result:MethodChannel.Result) {
        if(pending!=null){result.error("BUSY","Another file operation is active",null);return}
        pending=result;pendingExport=bytes
        startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).setType(type).addCategory(Intent.CATEGORY_OPENABLE).putExtra(Intent.EXTRA_TITLE,name),101)
    }
    @Deprecated("Activity result callback")
    override fun onActivityResult(requestCode:Int,resultCode:Int,data:Intent?) {
        super.onActivityResult(requestCode,resultCode,data)
        if(requestCode!=100 && requestCode!=101 && requestCode!=102)return
        val result=pending ?: return
        pending=null
        val uri=data?.data
        if(resultCode!=Activity.RESULT_OK || uri==null){pendingExport=null;result.success("");return}
        try {
            if(requestCode==101){
                contentResolver.openOutputStream(uri)?.use { it.write(pendingExport ?: ByteArray(0)) }
                pendingExport=null;result.success("saved");return
            }
            if(requestCode==102){
                val bytes=contentResolver.openInputStream(uri)?.use {
                    val output=ByteArrayOutputStream();val buffer=ByteArray(8192)
                    while(true){val n=it.read(buffer);if(n<0)break;if(output.size()+n>50000000)throw IllegalArgumentException("Backup is larger than 50 MB.");output.write(buffer,0,n)}
                    output.toByteArray()
                } ?: ByteArray(0)
                result.success(String(bytes,Charsets.UTF_8).removePrefix("\uFEFF"));return
            }
            val bytes=contentResolver.openInputStream(uri)?.use { val output=ByteArrayOutputStream();val buffer=ByteArray(8192);while(output.size()<=12000000){val n=it.read(buffer);if(n<0)break;output.write(buffer,0,n)};output.toByteArray() } ?: ByteArray(0)
            if(bytes.size>12000000){result.success(JSONObject().put("error","Maximum image size is 12 MB.").toString());return}
            var name="document.jpg"
            contentResolver.query(uri,null,null,null,null)?.use { c -> if(c.moveToFirst()){val i=c.getColumnIndex(OpenableColumns.DISPLAY_NAME);if(i>=0)name=c.getString(i)} }
            val mime=contentResolver.getType(uri) ?: "image/jpeg"
            result.success(JSONObject().put("name",name).put("image","data:"+mime+";base64,"+Base64.encodeToString(bytes,Base64.NO_WRAP)).toString())
        } catch(e:Exception){result.error("FILE_ERROR",e.message,null)}
    }
    private fun recognize(data:String,language:String,preferred:String,result:MethodChannel.Result){
        val bytes=Base64.decode(data.substringAfter(","),Base64.DEFAULT)
        val bounds=BitmapFactory.Options().apply{inJustDecodeBounds=true}
        BitmapFactory.decodeByteArray(bytes,0,bytes.size,bounds)
        if(bounds.outWidth<1 || bounds.outHeight<1){result.error("IMAGE","Invalid image",null);return}
        val opts=BitmapFactory.Options().apply{inSampleSize=1;while(maxOf(bounds.outWidth,bounds.outHeight)/inSampleSize>2400)inSampleSize*=2}
        val bmp=BitmapFactory.decodeByteArray(bytes,0,bytes.size,opts) ?: run{result.error("IMAGE","Invalid image",null);return}
        val enhanced=if(preferred=="enhanced") {
            Bitmap.createBitmap(bmp.width,bmp.height,Bitmap.Config.ARGB_8888).also { out ->
                val matrix=ColorMatrix().apply{setSaturation(0f);postConcat(ColorMatrix(floatArrayOf(1.35f,0f,0f,0f,-32f,0f,1.35f,0f,0f,-32f,0f,0f,1.35f,0f,-32f,0f,0f,0f,1f,0f)))}
                Canvas(out).drawBitmap(bmp,0f,0f,Paint().apply{colorFilter=ColorMatrixColorFilter(matrix)})
            }
        } else null
        val first=enhanced ?: bmp
        val recognizer=if(language.contains("hin")||language.contains("mar")) TextRecognition.getClient(DevanagariTextRecognizerOptions.Builder().build()) else TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
        fun answer(text:String,variant:String){
            result.success(JSONObject().put("text",text).put("quality","normal").put("variant",variant).toString())
        }
        try {
            recognizer.process(InputImage.fromBitmap(first,0)).addOnSuccessListener { full ->
                // A smaller, enlarged centre/lower crop makes invoice table cells readable
                // without running a second expensive pass over the entire page.
                val top=(first.height*.20f).toInt().coerceIn(0,first.height-1)
                val bottom=(first.height*.86f).toInt().coerceIn(top+1,first.height)
                val source=Bitmap.createBitmap(first,0,top,first.width,bottom-top)
                val scale=minOf(1.7f,2600f/source.width).coerceAtLeast(1f)
                val crop=if(scale>1.05f) Bitmap.createScaledBitmap(source,(source.width*scale).toInt(),(source.height*scale).toInt(),true) else source
                try {
                    recognizer.process(InputImage.fromBitmap(crop,0)).addOnSuccessListener { table ->
                        val fullText=full.text.trim()
                        val cropText=table.text.trim()
                        val combined=if(cropText.isNotEmpty() && !fullText.contains(cropText)) "$fullText\n\n$cropText" else fullText
                        answer(combined,if(cropText.isNotEmpty()) (if(enhanced!=null)"enhanced+table" else "original+table") else if(enhanced!=null)"enhanced" else "original")
                        recognizer.close()
                        if(crop!==source && !crop.isRecycled)crop.recycle()
                        if(!source.isRecycled)source.recycle()
                        if(enhanced!=null && !enhanced.isRecycled)enhanced.recycle()
                        if(!bmp.isRecycled)bmp.recycle()
                    }.addOnFailureListener {
                        answer(full.text,if(enhanced!=null)"enhanced" else "original")
                        recognizer.close()
                        if(crop!==source && !crop.isRecycled)crop.recycle()
                        if(!source.isRecycled)source.recycle()
                        if(enhanced!=null && !enhanced.isRecycled)enhanced.recycle()
                        if(!bmp.isRecycled)bmp.recycle()
                    }
                } catch(e:Exception) {
                    answer(full.text,if(enhanced!=null)"enhanced" else "original")
                    recognizer.close()
                    if(!source.isRecycled)source.recycle()
                    if(enhanced!=null && !enhanced.isRecycled)enhanced.recycle()
                    if(!bmp.isRecycled)bmp.recycle()
                }
            }.addOnFailureListener { e ->
                recognizer.close()
                if(enhanced!=null && !enhanced.isRecycled)enhanced.recycle()
                if(!bmp.isRecycled)bmp.recycle()
                result.error("OCR",e.message,null)
            }
        } catch(e:Exception) {
            recognizer.close()
            if(enhanced!=null && !enhanced.isRecycled)enhanced.recycle()
            if(!bmp.isRecycled)bmp.recycle()
            result.error("OCR",e.message,null)
        }
    }
    private fun translate(text:String,source:String,result:MethodChannel.Result){
        if(source=="en"){result.success(text);return}
        val lang=TranslateLanguage.fromLanguageTag(source)
        if(lang==null){result.error("LANGUAGE","Language unavailable",null);return}
        val t=Translation.getClient(TranslatorOptions.Builder().setSourceLanguage(lang).setTargetLanguage(TranslateLanguage.ENGLISH).build())
        t.downloadModelIfNeeded().addOnSuccessListener {
            t.translate(text).addOnSuccessListener { result.success(it);t.close() }.addOnFailureListener { e->result.error("TRANSLATION",e.message,null);t.close() }
        }.addOnFailureListener { e->result.error("TRANSLATION",e.message,null);t.close() }
    }
    private fun pdf(fields:Map<String,Any?>):ByteArray{
        val doc=PdfDocument();val paint=Paint().apply{textSize=13f;isAntiAlias=true}
        val lines=mutableListOf("SmartExtract AI - Verified document","")
        fields.filterKeys{!it.startsWith("_")&&it!="raw_text"}.forEach{(k,v)->lines.addAll((k.replace('_',' ')+": "+v.toString()).chunked(72))}
        lines.chunked(43).forEachIndexed { i, page ->
            val p=doc.startPage(PdfDocument.PageInfo.Builder(595,842,i+1).create());page.forEachIndexed{j,l->p.canvas.drawText(l,40f,45f+j*17f,paint)};doc.finishPage(p)
        }
        val out=ByteArrayOutputStream();doc.writeTo(out);doc.close();return out.toByteArray()
    }
}
