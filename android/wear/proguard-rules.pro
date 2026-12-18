# kotlinx.serialization: keep generated serializers of the app's own @Serializable classes.
-keepclassmembers @kotlinx.serialization.Serializable class com.example.watchptt.** {
    *** Companion;
    kotlinx.serialization.KSerializer serializer(...);
}
