package com.ardesian.hearth

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper

// A key-value store whose writes are on disk before they return. Pages keep
// their queued presses here (support/hearth_app.js#durableStorage), so a press
// saved a second before the battery died is still there at the next boot.
// SQLite with synchronous=FULL syncs every commit to storage; the web view's
// own localStorage writes lazily and can lose the last few seconds.
class DurableStore(context: Context) :
    SQLiteOpenHelper(context, "hearth_store.db", null, 1) {

    override fun onConfigure(db: SQLiteDatabase) {
        db.enableWriteAheadLogging()
        db.execSQL("PRAGMA synchronous=FULL")
    }

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL("CREATE TABLE kv (key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL)")
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {}

    fun get(key: String): String? =
        readableDatabase.query("kv", arrayOf("value"), "key = ?", arrayOf(key), null, null, null)
            .use { if (it.moveToFirst()) it.getString(0) else null }

    fun put(key: String, value: String) {
        val row = ContentValues().apply {
            put("key", key)
            put("value", value)
        }
        writableDatabase.insertWithOnConflict("kv", null, row, SQLiteDatabase.CONFLICT_REPLACE)
    }

    fun delete(key: String) {
        writableDatabase.delete("kv", "key = ?", arrayOf(key))
    }
}
