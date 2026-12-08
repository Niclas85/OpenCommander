package com.opencommander;

import android.content.ClipData;
import android.content.ContentResolver;
import android.content.ContentValues;
import android.content.Context;
import android.content.Intent;
import android.database.Cursor;
import android.net.Uri;
import android.os.Build;
import android.os.Environment;
import android.os.Process;
import android.provider.MediaStore;
import android.provider.OpenableColumns;
import android.webkit.MimeTypeMap;
import android.webkit.URLUtil;

import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.io.InterruptedIOException;
import java.io.OutputStream;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.nio.file.FileAlreadyExistsException;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.function.BooleanSupplier;
import javax.net.ssl.HttpsURLConnection;

/** Copies user-approved shares without granting the sender access to local paths. */
final class SharedDownload {
    static final int MAX_ITEMS = 32;

    static boolean isShare(Intent intent) {
        return intent != null && (Intent.ACTION_SEND.equals(intent.getAction())
                || Intent.ACTION_SEND_MULTIPLE.equals(intent.getAction()));
    }

    @SuppressWarnings("deprecation")
    static List<Uri> sources(Intent intent) {
        LinkedHashSet<Uri> files = new LinkedHashSet<>();
        ClipData clip = intent.getClipData();
        if (clip != null) {
            for (int index = 0; index < clip.getItemCount() && files.size() <= MAX_ITEMS; index++) {
                addFile(files, clip.getItemAt(index).getUri());
            }
        }
        if (Intent.ACTION_SEND_MULTIPLE.equals(intent.getAction())) {
            ArrayList<?> streams = intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM);
            if (streams != null) for (Object item : streams) {
                if (item instanceof Uri && files.size() <= MAX_ITEMS) addFile(files, (Uri) item);
            }
        } else {
            Object stream = intent.getParcelableExtra(Intent.EXTRA_STREAM);
            if (stream instanceof Uri) addFile(files, (Uri) stream);
        }
        if (files.isEmpty()) {
            CharSequence text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT);
            if (text != null) {
                try {
                    URI url = URI.create(text.toString().trim());
                    if (isHTTPS(url)) files.add(Uri.parse(url.toString()));
                } catch (IllegalArgumentException ignored) { }
            }
        }
        return new ArrayList<>(files);
    }

    private static void addFile(LinkedHashSet<Uri> files, Uri uri) {
        if (uri != null && ContentResolver.SCHEME_CONTENT.equals(uri.getScheme())
                && !FileContentProvider.AUTHORITY.equals(uri.getAuthority())) files.add(uri);
    }

    static boolean isLink(Uri uri) {
        return "https".equalsIgnoreCase(uri.getScheme());
    }

    private static boolean isHTTPS(URI uri) {
        return "https".equalsIgnoreCase(uri.getScheme())
                && uri.getHost() != null && uri.getRawUserInfo() == null;
    }

    static File directory() {
        return Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS);
    }

    static final class Saved {
        final File file;
        final Uri uri;
        final String name;
        final String mime;

        Saved(File file, Uri uri, String name, String mime) {
            this.file = file;
            this.uri = uri;
            this.name = name;
            this.mime = mime;
        }
    }

    static Saved save(Context context, Uri source, BooleanSupplier cancelled) throws IOException {
        checkCancelled(cancelled);
        ContentResolver resolver = context.getContentResolver();
        if (isLink(source)) {
            URI url = URI.create(source.toString());
            for (int redirects = 0; redirects <= 5 && isHTTPS(url); redirects++) {
                checkCancelled(cancelled);
                HttpsURLConnection connection = (HttpsURLConnection) url.toURL().openConnection();
                connection.setInstanceFollowRedirects(false);
                connection.setConnectTimeout(15_000);
                connection.setReadTimeout(15_000);
                try {
                    int status = connection.getResponseCode();
                    if (status == 301 || status == 302 || status == 303 || status == 307 || status == 308) {
                        String location = connection.getHeaderField("Location");
                        if (location == null) break;
                        url = url.resolve(location);
                        continue;
                    }
                    String mime = normalizedMime(connection.getContentType());
                    if (status != 200 || "text/html".equals(mime) || "application/xhtml+xml".equals(mime)) break;
                    String name = URLUtil.guessFileName(url.toString(),
                            connection.getHeaderField("Content-Disposition"), mime);
                    try (InputStream input = connection.getInputStream()) {
                        return saveStream(resolver, input, name, mime, connection.getContentLengthLong(), cancelled);
                    }
                } finally {
                    connection.disconnect();
                }
            }
            throw new IOException("The link did not return a downloadable file");
        }

        if (context.checkUriPermission(source, Process.myPid(), Process.myUid(),
                Intent.FLAG_GRANT_READ_URI_PERMISSION) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
            throw new IOException("No read grant for shared file");
        }
        String name = source.getLastPathSegment();
        try (Cursor cursor = resolver.query(source, new String[]{OpenableColumns.DISPLAY_NAME}, null, null, null)) {
            if (cursor != null && cursor.moveToFirst() && !cursor.isNull(0)) name = cursor.getString(0);
        } catch (IllegalArgumentException | UnsupportedOperationException ignored) { }
        String mime = normalizedMime(resolver.getType(source));
        if ("vnd.android.document/directory".equals(mime)) throw new IOException("Folders are not files");
        try (InputStream input = resolver.openInputStream(source)) {
            if (input == null) throw new IOException("The shared file could not be read");
            return saveStream(resolver, input, name, mime, -1, cancelled);
        }
    }

    private static Saved saveStream(ContentResolver resolver, InputStream input, String proposedName,
                                    String mime, long expectedBytes, BooleanSupplier cancelled) throws IOException {
        if ("application/octet-stream".equals(mime) && proposedName != null) {
            int dot = proposedName.lastIndexOf('.');
            if (dot >= 0) {
                String inferred = MimeTypeMap.getSingleton().getMimeTypeFromExtension(
                        proposedName.substring(dot + 1).toLowerCase(Locale.ROOT));
                if (inferred != null) mime = inferred;
            }
        }
        String name = cleanName(proposedName, mime);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            ContentValues values = new ContentValues();
            values.put(MediaStore.MediaColumns.DISPLAY_NAME, name);
            values.put(MediaStore.MediaColumns.MIME_TYPE, mime);
            values.put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/");
            values.put(MediaStore.MediaColumns.IS_PENDING, 1);
            Uri destination = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values);
            if (destination == null) throw new IOException("Could not create download");
            boolean published = false;
            try {
                try (OutputStream output = resolver.openOutputStream(destination, "w")) {
                    if (output == null) throw new IOException("Could not write download");
                    copy(input, output, expectedBytes, cancelled);
                }
                checkCancelled(cancelled);
                values.clear();
                values.put(MediaStore.MediaColumns.IS_PENDING, 0);
                if (resolver.update(destination, values, null, null) != 1) throw new IOException("Could not publish download");
                published = true;
                try (Cursor cursor = resolver.query(destination, new String[]{OpenableColumns.DISPLAY_NAME}, null, null, null)) {
                    if (cursor != null && cursor.moveToFirst() && !cursor.isNull(0)) name = cursor.getString(0);
                } catch (RuntimeException ignored) { }
                return new Saved(new File(directory(), name), destination, name, mime);
            } finally {
                if (!published) resolver.delete(destination, null, null);
            }
        }

        File folder = directory();
        if (!folder.isDirectory() && !folder.mkdirs()) throw new IOException("Could not create Downloads");
        File partial = File.createTempFile(".opencommander-", ".part", folder);
        try {
            try (OutputStream output = Files.newOutputStream(partial.toPath())) {
                copy(input, output, expectedBytes, cancelled);
            }
            for (int index = 0; index < 10_000; index++) {
                checkCancelled(cancelled);
                int dot = name.lastIndexOf('.');
                String candidate = index == 0 ? name : (dot <= 0 ? name + " (" + index + ")"
                        : name.substring(0, dot) + " (" + index + ")" + name.substring(dot));
                File destination = new File(folder, candidate);
                try {
                    // Exclusive rename on the Downloads filesystem; another writer
                    // must never lose an existing file to this import.
                    Files.createLink(destination.toPath(), partial.toPath());
                    return new Saved(destination, null, candidate, mime);
                } catch (FileAlreadyExistsException ignored) { }
                catch (UnsupportedOperationException | IOException noHardLinks) {
                    // Android shared storage often does not support hard links.
                    // Reserve the name exclusively before the same-directory rename.
                    if (!destination.createNewFile()) continue;
                    if (partial.renameTo(destination)) return new Saved(destination, null, candidate, mime);
                    destination.delete();
                    throw new IOException("Could not publish download", noHardLinks);
                }
            }
            throw new IOException("Too many files with the same name");
        } finally {
            partial.delete();
        }
    }

    private static void copy(InputStream input, OutputStream output, long expectedBytes,
                             BooleanSupplier cancelled) throws IOException {
        byte[] buffer = new byte[64 * 1024];
        long total = 0;
        int count;
        while ((count = input.read(buffer)) != -1) {
            checkCancelled(cancelled);
            output.write(buffer, 0, count);
            total += count;
        }
        if (expectedBytes >= 0 && total != expectedBytes) throw new IOException("Incomplete download");
        checkCancelled(cancelled);
    }

    private static void checkCancelled(BooleanSupplier cancelled) throws InterruptedIOException {
        if (cancelled.getAsBoolean()) throw new InterruptedIOException("Cancelled");
    }

    private static String normalizedMime(String type) {
        return type == null ? "application/octet-stream" : type.split(";", 2)[0].trim().toLowerCase(Locale.ROOT);
    }

    private static String cleanName(String name, String mime) {
        String safe = name == null ? "" : name.replaceAll("[/\\\\:*?\"<>|\\p{Cntrl}]", "_").trim();
        while (safe.startsWith(".")) safe = safe.substring(1);
        if (safe.isEmpty()) safe = "Download";
        if (safe.lastIndexOf('.') < 0) {
            String extension = MimeTypeMap.getSingleton().getExtensionFromMimeType(mime);
            if (extension != null) safe += "." + extension;
        }
        if (safe.getBytes(StandardCharsets.UTF_8).length <= 232) return safe;
        int dot = safe.lastIndexOf('.');
        String suffix = dot > 0 && safe.length() - dot <= 12 ? safe.substring(dot) : "";
        int available = 232 - suffix.getBytes(StandardCharsets.UTF_8).length;
        int end = 0;
        while (end < safe.length()) {
            int next = safe.offsetByCodePoints(end, 1);
            available -= safe.substring(end, next).getBytes(StandardCharsets.UTF_8).length;
            if (available < 0) break;
            end = next;
        }
        return safe.substring(0, end) + suffix;
    }

    private SharedDownload() { }
}
