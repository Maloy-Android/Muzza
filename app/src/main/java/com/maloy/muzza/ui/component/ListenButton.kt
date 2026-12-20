package com.maloy.muzza.ui.component

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.size
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.sin

private const val LOBES = 10
private const val LOBE_DEPTH = 0.052f // lobe amplitude relative to the radius
private const val IDLE_SCALE = 0.84f
private const val BREATHE_MIN = 0.934f
private const val RIPPLE_REACH = 0.27f
private const val RIPPLE_ALPHA = 0.28f

/**
 * The song recognition button: a circle at rest that morphs into a ten-lobed scalloped
 * shape while listening, breathes slowly, sends out fading ripples, and bobs the bars of
 * its music icon. Ripple strength follows the microphone [level] (0 to 1).
 */
@Composable
fun ListenButton(
    listening: Boolean,
    level: Float,
    onClick: () -> Unit,
    contentDescription: String,
    modifier: Modifier = Modifier,
    size: Dp = 290.dp,
) {
    val colors = MaterialTheme.colorScheme
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()

    val morph by animateFloatAsState(
        targetValue = if (listening) 1f else 0f,
        animationSpec = spring(dampingRatio = Spring.DampingRatioMediumBouncy, stiffness = Spring.StiffnessLow),
        label = "morph",
    )
    val pressScale by animateFloatAsState(
        targetValue = if (pressed) 0.9f else 1f,
        animationSpec = spring(dampingRatio = Spring.DampingRatioMediumBouncy),
        label = "press",
    )
    val shapeColor by animateColorAsState(
        if (listening) colors.primary else colors.onSurfaceVariant, tween(450), label = "shape",
    )
    val iconColor by animateColorAsState(
        if (listening) colors.primaryContainer else colors.surface, tween(450), label = "icon",
    )
    val smoothLevel by animateFloatAsState(level, tween(150), label = "level")

    val transition = rememberInfiniteTransition(label = "listen")
    val breathe by transition.animateFloat(
        initialValue = 1f, targetValue = BREATHE_MIN,
        animationSpec = infiniteRepeatable(tween(1500, easing = FastOutSlowInEasing), RepeatMode.Reverse),
        label = "breathe",
    )
    val ripple by transition.animateFloat(
        initialValue = 0f, targetValue = 1f,
        animationSpec = infiniteRepeatable(tween(1500, easing = LinearEasing)),
        label = "ripple",
    )
    val bob by transition.animateFloat(
        initialValue = 0f, targetValue = (2 * PI).toFloat(),
        animationSpec = infiniteRepeatable(tween(1100, easing = LinearEasing)),
        label = "bob",
    )

    Canvas(
        modifier = modifier
            .size(size)
            .semantics { this.contentDescription = contentDescription }
            .clickable(interactionSource = interaction, indication = null, role = Role.Button, onClick = onClick),
    ) {
        // The ripple reaches 1 + RIPPLE_REACH times the shape, so size the shape to fit.
        val maxRadius = min(this.size.width, this.size.height) / 2 / (1 + RIPPLE_REACH) / (1 + LOBE_DEPTH)
        val scale = (IDLE_SCALE + (1 - IDLE_SCALE) * morph) * pressScale *
            (1 - (1 - breathe) * morph)
        val radius = maxRadius * scale
        val depth = LOBE_DEPTH * morph.coerceIn(0f, 1.2f)

        if (morph > 0.01f) {
            val eased = 1 - (1 - ripple) * (1 - ripple) * (1 - ripple) // decelerate
            val alpha = RIPPLE_ALPHA * sin(PI * ripple).toFloat() * morph.coerceIn(0f, 1f) *
                (0.55f + 0.45f * smoothLevel)
            drawPath(scallop(center, radius * (1 + RIPPLE_REACH * eased), depth), shapeColor.copy(alpha = alpha))
        }
        drawPath(scallop(center, radius, depth), shapeColor)
        drawMusicIcon(center, radius * 0.62f, iconColor, if (listening) bob else null, morph)
    }
}

private fun scallop(center: Offset, radius: Float, depth: Float): Path = Path().apply {
    val steps = 180
    for (i in 0..steps) {
        // Start at the top with a lobe pointing up.
        val theta = 2 * PI * i / steps - PI / 2
        val r = radius * (1 + depth * cos(LOBES * (theta + PI / 2))).toFloat()
        val x = center.x + r * cos(theta).toFloat()
        val y = center.y + r * sin(theta).toFloat()
        if (i == 0) moveTo(x, y) else lineTo(x, y)
    }
    close()
}

/** A note with two level bars; [phase] animates the bars while listening. */
private fun DrawScope.drawMusicIcon(center: Offset, extent: Float, color: Color, phase: Float?, morph: Float) {
    val u = extent / 50f // icon is drawn on a 100 x 100 grid centred on [center]
    fun p(x: Float, y: Float) = Offset(center.x + (x - 50) * u, center.y + (y - 50) * u)
    val amp = if (phase == null) 0f else 5f * morph.coerceIn(0f, 1f)
    fun bar(x: Float, top: Float, bottom: Float, offset: Float) {
        val tl = p(x, top + offset)
        drawRoundRect(color, tl, Size(9 * u, (bottom - top) * u), CornerRadius(4.5f * u))
    }
    val b1 = if (phase == null) 0f else sin(phase) * amp
    val b2 = if (phase == null) 0f else sin(phase + 2.1f) * amp
    val note = if (phase == null) 0f else sin(phase + 4.2f) * amp * 0.4f
    // Note: head and stem.
    drawCircle(color, 15 * u, p(31f, 67f + note))
    drawRoundRect(color, p(37f, 18f + note), Size(9 * u, 50 * u), CornerRadius(4.5f * u))
    bar(55f, 30f, 66f, b1)
    bar(70f, 40f, 58f, b2)
}
