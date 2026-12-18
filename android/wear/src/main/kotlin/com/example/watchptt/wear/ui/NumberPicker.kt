package com.example.watchptt.wear.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.wear.compose.material3.Button
import androidx.wear.compose.material3.MaterialTheme
import androidx.wear.compose.material3.PickerGroup
import androidx.wear.compose.material3.ScreenScaffold
import androidx.wear.compose.material3.Text
import androidx.wear.compose.material3.rememberPickerState
import com.example.watchptt.core.protocol.NUMBER_RANGE
import com.example.watchptt.wear.R

/**
 * 3-digit entry (100-999) with three digit wheels: the rotating crown/bezel turns the selected
 * wheel, touch selects and scrolls a wheel (ARCHITECTURE 4.2).
 *
 * @param validate returns an error message resource for a number that cannot be used (shown
 *   instead of the title; the screen stays open), or null
 */
@Composable
fun NumberPickerScreen(
    title: String,
    initial: Int,
    validate: (Int) -> Int? = { null },
    onConfirm: (Int) -> Unit,
) {
    val start = initial.takeIf { it in NUMBER_RANGE } ?: NUMBER_RANGE.first
    val hundreds = rememberPickerState(initialNumberOfOptions = 9, initiallySelectedIndex = start / 100 - 1)
    val tens = rememberPickerState(initialNumberOfOptions = 10, initiallySelectedIndex = (start / 10) % 10)
    val ones = rememberPickerState(initialNumberOfOptions = 10, initiallySelectedIndex = start % 10)
    val states = listOf(hundreds, tens, ones)
    var selected by rememberSaveable { mutableIntStateOf(0) }
    var error by rememberSaveable { mutableStateOf<Int?>(null) }
    val digitLabels = listOf(
        stringResource(R.string.digit_hundreds),
        stringResource(R.string.digit_tens),
        stringResource(R.string.digit_ones),
    )

    fun value(): Int = (hundreds.selectedOptionIndex + 1) * 100 + tens.selectedOptionIndex * 10 + ones.selectedOptionIndex

    ScreenScaffold { _ ->
        Column(
            Modifier
                .fillMaxSize()
                .padding(top = 28.dp, bottom = 8.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.SpaceBetween,
        ) {
            val errorRes = error
            if (errorRes != null) {
                Text(
                    stringResource(errorRes),
                    style = MaterialTheme.typography.titleSmall,
                    color = MaterialTheme.colorScheme.error,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.padding(horizontal = 24.dp),
                )
            } else {
                Text(title, style = MaterialTheme.typography.titleSmall, textAlign = TextAlign.Center)
            }
            PickerGroup(
                selectedPickerState = states[selected],
                autoCenter = false,
                modifier = Modifier.fillMaxWidth(),
            ) {
                states.forEachIndexed { index, state ->
                    PickerGroupItem(
                        pickerState = state,
                        selected = selected == index,
                        onSelected = { selected = index },
                        modifier = Modifier.width(40.dp),
                        contentDescription = { "${digitLabels[index]} ${if (index == 0) state.selectedOptionIndex + 1 else state.selectedOptionIndex}" },
                        option = { optionIndex, _ ->
                            Text(
                                text = if (index == 0) "${optionIndex + 1}" else "$optionIndex",
                                style = MaterialTheme.typography.displayMedium,
                            )
                        },
                    )
                }
            }
            Button(
                onClick = {
                    val number = value()
                    val problem = validate(number)
                    error = problem
                    if (problem == null) onConfirm(number)
                },
                label = { Text(stringResource(R.string.action_ok)) },
            )
        }
    }
}
